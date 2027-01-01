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
        case .touchesArea: parts.append("As alternativas também passam por área mapeada ou perto dela.")
        case .indeterminate: parts.append("Rota alternativa não verificada.")
        case nil: break
        }
        return parts.joined(separator: " ")
    }
    /// Busca ou destino só foram achados no nível de bairro: o trajeto pode estar deslocado.
    let approximate: Bool
    var drivingMinutes: Double? = nil

    static func estimatedMinutes(seconds: Double, confirmed: Bool) -> Double? {
        guard confirmed, seconds.isFinite, seconds > 0 else { return nil }
        return seconds / 60
    }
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
        let street: String?
        let door: String?
        let city: String?
        func confirms(_ address: String) -> Bool {
            !approximate && WazeLink.matches(address, street: street, number: door, city: city)
        }
        func unnumbered(_ address: String) -> Bool {
            !approximate && WazeLink.matchesUnnumbered(address, street: street, city: city)
        }
        func streetOnly(_ address: String) -> Bool {
            !approximate && WazeLink.matchesStreetOnly(address, street: street, city: city)
        }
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
    private var routeCache: [String: (at: ContinuousClock.Instant, value: RouteAssessment)] = [:]
    private var routeOrder: [String] = []
    private var driveCache: [String: (at: ContinuousClock.Instant, value: Drive)] = [:]
    private var driveOrder: [String] = []
    /// Geocodificação em andamento por endereço: destino, rota e volta pedem o mesmo endereço quase juntos,
    /// e sem isto a Apple recebia até três pedidos iguais antes de o primeiro voltar para o cache.
    private var geoInFlight: [String: Task<GeoResult, Never>] = [:]
    /// Endereços que a Apple disse não achar há pouco. Destino, rota e volta da mesma oferta pedem o mesmo
    /// endereço em sequência: sem isto, um endereço lido errado pelo OCR custava até três consultas.
    private var geoMisses = RecentMisses()
    private static let cacheLimit = 50

    private enum GeoResult {
        case found(Geocoded)
        case notFound
        case failed
    }

    /// Telemetria (10/12/2026): resultado de cada consulta ao mapa, sem endereço. Antes o erro era engolido
    /// e o cartão só dizia "sem rede ou endereço não achado".
    /// `background` é lido quando o pedido sai: a pergunta é se a Apple atende com o app no fundo, e a
    /// resposta pode voltar depois de o motorista abrir o app.
    private static func report(_ kind: String, _ outcome: String, background: Bool) {
        MetricsStore.shared.record(.mapLookup(kind: kind, outcome: outcome, background: background))
    }

    /// Só `.background` conta como fundo. `.inactive` é o app na frente com a Central de Controle ou um
    /// alerta por cima, e a rede se comporta como em primeiro plano.
    private static var inBackground: Bool { UIApplication.shared.applicationState == .background }

    private static func outcome(of error: Error) -> String {
        if error is CancellationError { return MapLookupOutcome.cancelled }
        let ns = error as NSError
        return MapLookupOutcome.label(domain: ns.domain, code: ns.code)
    }

    /// Rota de carro. Mesmo resultado de antes (nil em qualquer falha), agora com o motivo na telemetria.
    private static func directions(_ request: MKDirections.Request) async -> MKDirections.Response? {
        let background = inBackground
        do {
            let response = try await MKDirections(request: request).calculate()
            report("rota", response.routes.isEmpty ? MapLookupOutcome.noResult : MapLookupOutcome.ok,
                   background: background)
            return response
        } catch {
            // Oferta nova cancela a checagem da anterior: isso não é falha da Apple.
            report("rota", Task.isCancelled ? MapLookupOutcome.cancelled : outcome(of: error),
                   background: background)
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
        guard g.confirms(address) else { return nil }
        if g.outsideRio { return RiskAssessment(level: .outsideCoverage, approximate: false) }
        let point = GeoPoint(lat: g.coordinate.latitude, lon: g.coordinate.longitude)
        guard let level = Self.destinationLevel(point: point, locality: g.locality, index: index,
                                                ignoring: SettingsStore.ignoredZoneKeys) else { return nil }
        return RiskAssessment(level: level, approximate: g.approximate)
    }

    /// Rua sem número, como a Lalamove mostra antes do aceite. O ponto é um lugar qualquer da rua: serve para
    /// avisar de área mapeada, nunca para dizer que o destino está livre. Sem área no ponto, nil.
    func assess(street address: String) async -> RiskAssessment? {
        guard let index = RiskZoneIndex.bundled, let g = await geocode(address), g.unnumbered(address) else { return nil }
        let point = GeoPoint(lat: g.coordinate.latitude, lon: g.coordinate.longitude)
        let level = Self.destinationLevel(point: point, locality: g.locality, index: index,
                                          ignoring: SettingsStore.ignoredZoneKeys)
        return Self.streetLevel(level).map { RiskAssessment(level: $0, approximate: true) }
    }

    nonisolated static func streetLevel(_ level: RiskLevel?) -> RiskLevel? {
        switch level {
        case .inside?, .near?, .outsideCoverage?: return level
        case .clear?, nil: return nil
        }
    }

    // MARK: Coordenada para abrir a navegação

    struct MapPoint: Equatable {
        let latitude: Double
        let longitude: Double
        /// Sem rua, sem cidade confirmada ou sem o número que o endereço pedia: o ponto pode não ser o endereço.
        let approximate: Bool
        /// Aproximado, mas a rua e o município conferem. Falta só o número, comum no embarque da Uber.
        var onStreet = false

        var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    }

    /// Endereço -> coordenada, com o mesmo cache e a mesma vigia da checagem de risco. Usado quando o
    /// motorista toca em "Abrir no Waze": o endereço vai à Apple nesse toque, mesmo com o alerta de área
    /// de risco desligado. nil = Apple não achou ou sem rede.
    func coordinate(for address: String) async -> MapPoint? {
        guard let g = await geocode(address) else { return nil }
        return MapPoint(latitude: g.coordinate.latitude, longitude: g.coordinate.longitude,
                        approximate: !g.confirms(address), onStreet: g.streetOnly(address))
    }

    /// Trecho entre dois pontos para o mapa das corridas. De carro, porque a Apple não tem rota de moto.
    struct Leg { let km: Double; let minutes: Double; let path: [CLLocationCoordinate2D] }

    func leg(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async -> Leg? {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
        request.transportType = .automobile
        guard let route = await Self.directions(request)?.routes.first, route.distance.isFinite,
              route.expectedTravelTime.isFinite, route.expectedTravelTime > 0 else { return nil }
        return Leg(km: route.distance / 1_000, minutes: route.expectedTravelTime / 60,
                   path: route.polyline.geoPoints.map { .init(latitude: $0.lat, longitude: $0.lon) })
    }

    // MARK: Volta para casa

    struct Drive: Equatable { let km: Double; let minutes: Double }

    /// Rota de carro entre dois endereços. nil = não deu (sem rede, endereço não achado, Apple recusou).
    func drive(from origin: String, to destination: String) async -> Drive? {
        let key = Self.normalized(origin) + ">" + Self.normalized(destination)
        guard !Self.normalized(origin).isEmpty, !Self.normalized(destination).isEmpty else { return nil }
        if let hit = driveCache[key], hit.at.duration(to: .now) < .seconds(300) { return hit.value }
        guard let from = await geocode(origin), let to = await geocode(destination),
              from.confirms(origin), to.confirms(destination) else { return nil }
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to.coordinate))
        request.transportType = .automobile
        guard let route = await Self.directions(request)?.routes.first,
              route.distance.isFinite, route.distance >= 0, route.expectedTravelTime.isFinite,
              route.expectedTravelTime > 0 else { return nil }
        let result = Drive(km: route.distance / 1000, minutes: route.expectedTravelTime / 60)
        driveCache[key] = (.now, result)
        driveOrder.removeAll { $0 == key }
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
        if let hit = routeCache[key], hit.at.duration(to: .now) < .seconds(300) { return hit.value }

        guard let from = await geocode(pickup), let to = await geocode(destination),
              (from.confirms(pickup) || from.streetOnly(pickup)), to.confirms(destination),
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
            approximate: !from.confirms(pickup),
            drivingMinutes: RouteAssessment.estimatedMinutes(seconds: first.expectedTravelTime,
                confirmed: from.confirms(pickup) && to.confirms(destination)))
        routeCache[key] = (.now, result)
        routeOrder.removeAll { $0 == key }
        routeOrder.append(key)
        if routeOrder.count > Self.cacheLimit { routeCache[routeOrder.removeFirst()] = nil }
        return result
    }

    // MARK: Geocodificação

    private func geocode(_ address: String) async -> Geocoded? {
        let key = Self.normalized(address)
        guard !key.isEmpty else { return nil }
        if let hit = geoCache[key] { return hit }
        if geoMisses.contains(key) { return nil }
        if let running = geoInFlight[key] {
            if case .found(let hit) = await running.value { return hit }
            return nil
        }

        let query = Self.query(for: address)
        // Tarefa solta de propósito: quem pediu primeiro pode ser cancelado por uma oferta nova, e os
        // outros que esperam o mesmo endereço não podem herdar esse cancelamento.
        let task = Task { @MainActor () -> GeoResult in
            let background = Self.inBackground
            guard let request = MKGeocodingRequest(addressString: query) else {
                Self.report("geocodificacao", "pedido invalido", background: background)
                return .notFound
            }
            request.region = Self.rioRegion
            request.preferredLocale = Locale(identifier: "pt_BR")
            let item: MKMapItem
            do {
                guard let first = try await request.mapItems.first else {
                    Self.report("geocodificacao", MapLookupOutcome.noResult, background: background)
                    return .notFound
                }
                item = first
            } catch {
                Self.report("geocodificacao", Self.outcome(of: error), background: background)
                let ns = error as NSError
                return MapLookupOutcome.isNotFound(domain: ns.domain, code: ns.code) ? .notFound : .failed
            }
            Self.report("geocodificacao", MapLookupOutcome.ok, background: background)
            // `placemark` foi deprecado no iOS 26, mas é o caminho que a Apple ainda indica para cidade e rua.
            let placemark = item.placemark
            return .found(Geocoded(coordinate: placemark.coordinate,
                                   // Sem rua ou sem cidade confirmada: o ponto pode não ser o endereço.
                                   approximate: placemark.thoroughfare == nil || placemark.locality == nil,
                                   street: placemark.thoroughfare, door: placemark.subThoroughfare,
                                   city: placemark.locality,
                                   locality: Self.locality(from: placemark.locality)))
        }
        geoInFlight[key] = task
        let result = await task.value
        geoInFlight[key] = nil
        switch result {
        case .found(let hit):
            geoCache[key] = hit
            geoOrder.append(key)
            if geoOrder.count > Self.cacheLimit { geoCache[geoOrder.removeFirst()] = nil }
            return hit
        case .notFound:
            geoMisses.insert(key)   // por 5 min; depois a Apple é consultada de novo
            return nil
        case .failed:
            return nil   // rede ou servidor: não entra em cache, a próxima oferta tenta de novo
        }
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
