import CoreLocation
import Foundation
import MapKit
import UIKit

/// Resultado da checagem do destino de uma oferta.
struct RiskAssessment: Equatable {
    let level: RiskLevel
    /// A Apple só achou o bairro ou a cidade, não a rua. O ponto pode estar longe do endereço real.
    let approximate: Bool
}

/// Resultado da checagem do trajeto busca -> destino.
struct RouteAssessment: Equatable {
    /// Rota principal devolvida pela Apple, de carro.
    let primary: RiskZoneIndex.RouteRisk
    enum State: Equatable { case clear, touchesArea, indeterminate }

    static func state(for risk: RiskZoneIndex.RouteRisk) -> State {
        if !risk.hits.isEmpty { return .touchesArea }
        return risk.isClear ? .clear : .indeterminate
    }

    var state: State { Self.state(for: primary) }
    // nil significa que a Apple não ofereceu alternativa.
    let alternative: State?

    static func bestAlternative(_ routes: [RiskZoneIndex.RouteRisk]) -> State? {
        let states = routes.map { state(for: $0) }
        if states.contains(.clear) { return .clear }
        if states.contains(.indeterminate) { return .indeterminate }
        return states.first
    }

    static let unverifiedText = "Trajeto de carro não verificado por falta de cobertura confirmada."
    var notes: String {
        var parts: [String] = []
        if !primary.isComplete || !primary.municipalCoverageVerified {
            parts.append("Cobertura do trajeto de carro não confirmada.")
        }
        switch alternative {
        case .clear: parts.append("Há rota alternativa fora das áreas.")
        case .touchesArea: parts.append("As alternativas também passam por área de risco ou perto dela.")
        case .indeterminate: parts.append("Rota alternativa não verificada.")
        case nil: break
        }
        return parts.joined(separator: " ")
    }
    /// Busca ou destino só foram achados no nível de bairro: o trajeto pode estar deslocado.
    let approximate: Bool
}

/// Endereço -> coordenada (MapKit, servidor da Apple) -> índice local de áreas. Fase 2 acrescenta o trajeto.
///
/// Privacidade: o texto do endereço do passageiro sai do iPhone para a Apple na geocodificação, e a rota
/// pede à Apple o caminho entre as duas coordenadas. Os endereços de busca e de destino, uma vez cada,
/// com cache em memória, nunca gravado. Desligável em Ajustes.
///
/// HIPÓTESES não testadas no aparelho (08/12/2026): a Apple aceita geocodificar e pedir rota com o app em
/// segundo plano, e `MKDirections` demora poucos segundos. Se falhar, o resultado vem nil e o cartão mostra
/// "não verificada". A Apple não tem rota de moto: `.automobile` é aproximação, a moto pode cortar caminho.
@MainActor
final class RiskCheckService {

    static let shared = RiskCheckService()

    private struct Geocoded {
        let coordinate: CLLocationCoordinate2D
        let approximate: Bool
        let locality: Locality
        var outsideRio: Bool { locality == .other }
    }

    /// Município que a Apple devolveu para o ponto. `.unknown` = sem `locality`.
    enum Locality: Equatable { case rio, other, unknown }

    nonisolated static func locality(from raw: String?) -> Locality {
        guard let raw else { return .unknown }
        return normalized(raw) == "rio de janeiro" ? .rio : .other
    }

    /// Identificação não depende de cobertura: `inside` e `near` sempre saem. `clear` só com município
    /// confirmado como Rio. Sem município e sem área, nil (não dá para afirmar que está livre).
    nonisolated static func destinationLevel(point: GeoPoint, locality: Locality, index: RiskZoneIndex,
                                             ignoring: Set<String> = []) -> RiskLevel? {
        if locality == .other { return .outsideCoverage }
        let level = index.classify(point, ignoring: ignoring)
        switch level {
        case .inside, .near: return level
        case .clear, .outsideCoverage: return locality == .rio ? level : nil
        }
    }

    private var geoCache: [String: Geocoded] = [:]
    private var geoOrder: [String] = []
    private var routeCache: [String: RouteAssessment] = [:]
    private var routeOrder: [String] = []
    private var driveCache: [String: Drive] = [:]
    private var driveOrder: [String] = []
    /// Geocodificação em andamento por endereço: destino, rota e volta pedem o mesmo endereço quase juntos,
    /// e sem isto a Apple recebia até três pedidos iguais antes de o primeiro voltar para o cache.
    private var geoInFlight: [String: Task<Geocoded?, Never>] = [:]
    private static let cacheLimit = 50

    /// Telemetria (10/12/2026): resultado de cada consulta ao mapa, sem endereço. Antes o erro era engolido
    /// e o cartão só dizia "sem rede ou endereço não achado".
    private static func report(_ kind: String, _ outcome: String) {
        MetricsStore.shared.record(.mapLookup(kind: kind, outcome: outcome,
                                              background: UIApplication.shared.applicationState != .active))
    }

    private static func outcome(of error: Error) -> String {
        let ns = error as NSError
        return "erro \(ns.domain) \(ns.code)"
    }

    /// Rota de carro. Mesmo resultado de antes (nil em qualquer falha), agora com o motivo na telemetria.
    private static func directions(_ request: MKDirections.Request) async -> MKDirections.Response? {
        do {
            let response = try await MKDirections(request: request).calculate()
            report("rota", response.routes.isEmpty ? "sem resultado" : "ok")
            return response
        } catch {
            report("rota", outcome(of: error))
            return nil
        }
    }

    // Retângulo do município do Rio para guiar a geocodificação.
    private static let rioRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: -22.91, longitude: -43.45),
        span: MKCoordinateSpan(latitudeDelta: 0.5, longitudeDelta: 0.8))

    // MARK: Destino

    /// nil = não deu para verificar (sem base, sem rede, Apple recusou ou endereço não achado).
    func assess(destination address: String) async -> RiskAssessment? {
        guard let index = RiskZoneIndex.bundled, let g = await geocode(address) else { return nil }
        if g.outsideRio { return RiskAssessment(level: .outsideCoverage, approximate: false) }
        let point = GeoPoint(lat: g.coordinate.latitude, lon: g.coordinate.longitude)
        guard let level = Self.destinationLevel(point: point, locality: g.locality, index: index,
                                                ignoring: SettingsStore.ignoredZoneKeys) else { return nil }
        return RiskAssessment(level: level, approximate: g.approximate)
    }

    // MARK: Volta para casa

    struct Drive: Equatable { let km: Double; let minutes: Double }

    /// Rota de carro entre dois endereços. nil = não deu (sem rede, endereço não achado, Apple recusou).
    func drive(from origin: String, to destination: String) async -> Drive? {
        let key = Self.normalized(origin) + ">" + Self.normalized(destination)
        guard !Self.normalized(origin).isEmpty, !Self.normalized(destination).isEmpty else { return nil }
        if let hit = driveCache[key] { return hit }
        guard let from = await geocode(origin), let to = await geocode(destination) else { return nil }
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to.coordinate))
        request.transportType = .automobile
        guard let route = await Self.directions(request)?.routes.first else { return nil }
        let result = Drive(km: route.distance / 1000, minutes: route.expectedTravelTime / 60)
        driveCache[key] = result
        driveOrder.append(key)
        if driveOrder.count > Self.cacheLimit { driveCache[driveOrder.removeFirst()] = nil }
        return result
    }

    // MARK: Rota

    /// Trajeto de carro busca -> destino contra as áreas. nil = não deu para verificar.
    /// Só o trecho pago: o app não sabe onde o motorista está.
    func assessRoute(pickup: String, destination: String) async -> RouteAssessment? {
        let ignored = SettingsStore.ignoredZoneKeys
        // A lista de ignoradas entra na chave: mudar a lista não pode servir resultado velho.
        let key = Self.normalized(pickup) + ">" + Self.normalized(destination) + "|" + ignored.sorted().joined(separator: ",")
        guard !Self.normalized(pickup).isEmpty, !Self.normalized(destination).isEmpty,
              let index = RiskZoneIndex.bundled else { return nil }
        if let hit = routeCache[key] { return hit }

        guard let from = await geocode(pickup), let to = await geocode(destination),
              !from.outsideRio, !to.outsideRio else { return nil }

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to.coordinate))
        request.transportType = .automobile
        request.requestsAlternateRoutes = true
        guard let response = await Self.directions(request),
              let first = response.routes.first else { return nil }

        let near = RiskZoneIndex.routeNearMeters
        let primary = index.routeRisk(first.polyline.geoPoints, ignoring: ignored).keepingHits(within: near)
        let alternatives = response.routes.dropFirst().map {
            index.routeRisk($0.polyline.geoPoints, ignoring: ignored).keepingHits(within: near)
        }
        let result = RouteAssessment(
            primary: primary,
            alternative: RouteAssessment.bestAlternative(alternatives),
            approximate: from.approximate || to.approximate)
        routeCache[key] = result
        routeOrder.append(key)
        if routeOrder.count > Self.cacheLimit { routeCache[routeOrder.removeFirst()] = nil }
        return result
    }

    // MARK: Geocodificação

    private func geocode(_ address: String) async -> Geocoded? {
        let key = Self.normalized(address)
        guard !key.isEmpty else { return nil }
        if let hit = geoCache[key] { return hit }
        if let running = geoInFlight[key] { return await running.value }

        let query = Self.query(for: address)
        let task = Task { @MainActor () -> Geocoded? in
            guard let request = MKGeocodingRequest(addressString: query) else {
                Self.report("geocodificacao", "pedido invalido")
                return nil
            }
            request.region = Self.rioRegion
            request.preferredLocale = Locale(identifier: "pt_BR")
            let item: MKMapItem
            do {
                guard let first = try await request.mapItems.first else {
                    Self.report("geocodificacao", "sem resultado")
                    return nil
                }
                item = first
            } catch {
                Self.report("geocodificacao", Self.outcome(of: error))
                return nil
            }
            Self.report("geocodificacao", "ok")
            // `placemark` foi deprecado no iOS 26, mas é o caminho que a Apple ainda indica para cidade e rua.
            let placemark = item.placemark
            return Geocoded(coordinate: placemark.coordinate,
                            // Sem rua ou sem cidade confirmada: o ponto pode não ser o endereço.
                            approximate: placemark.thoroughfare == nil || placemark.locality == nil,
                            locality: Self.locality(from: placemark.locality))
        }
        geoInFlight[key] = task
        let result = await task.value
        geoInFlight[key] = nil
        guard let result else { return nil }   // falha não entra no cache: a próxima oferta tenta de novo
        geoCache[key] = result
        geoOrder.append(key)
        if geoOrder.count > Self.cacheLimit { geoCache[geoOrder.removeFirst()] = nil }
        return result
    }

    /// Acrescenta a cidade quando o OCR não trouxe, para o bairro homônimo de outra cidade não ganhar.
    nonisolated static func query(for address: String) -> String {
        normalized(address).contains("rio de janeiro") ? address : address + ", Rio de Janeiro, RJ, Brasil"
    }

    nonisolated static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

extension MKPolyline {
    /// Vértices da polilinha como pontos geográficos simples.
    var geoPoints: [GeoPoint] {
        guard pointCount > 0 else { return [] }
        var coords = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: pointCount)
        getCoordinates(&coords, range: NSRange(location: 0, length: pointCount))
        return coords.map { GeoPoint(lat: $0.latitude, lon: $0.longitude) }
    }
}
