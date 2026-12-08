import CoreLocation
import Foundation
import MapKit

/// Resultado da checagem do destino de uma oferta.
struct RiskAssessment: Equatable {
    let level: RiskLevel
    /// A Apple só achou o bairro ou a cidade, não a rua. O ponto pode estar longe do endereço real.
    let approximate: Bool
}

/// Endereço do destino -> coordenada (MapKit, servidor da Apple) -> índice local de áreas.
///
/// Privacidade: o texto do endereço do passageiro sai do iPhone para a Apple na geocodificação.
/// Só o texto do destino, uma vez por endereço (cache em memória, nunca gravado). Desligável em Ajustes.
///
/// HIPÓTESE não testada no aparelho (07/12/2026): a doc do CLGeocoder recomenda não iniciar geocodificação
/// com o app em segundo plano, mas não documenta bloqueio. Se a Apple recusar, o resultado vem nil e o
/// cartão mostra "não verificado".
@MainActor
final class RiskCheckService {

    static let shared = RiskCheckService()

    private var cache: [String: RiskAssessment] = [:]
    private var cacheOrder: [String] = []
    private static let cacheLimit = 50

    // Retângulo do município do Rio para guiar a geocodificação.
    private static let rioRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: -22.91, longitude: -43.45),
        span: MKCoordinateSpan(latitudeDelta: 0.5, longitudeDelta: 0.8))

    /// nil = não deu para verificar (sem base, sem rede, Apple recusou ou endereço não achado).
    func assess(destination address: String) async -> RiskAssessment? {
        let key = Self.normalized(address)
        guard !key.isEmpty, let index = RiskZoneIndex.bundled else { return nil }
        if let hit = cache[key] { return hit }

        guard let request = MKGeocodingRequest(addressString: Self.query(for: address)) else { return nil }
        request.region = Self.rioRegion
        request.preferredLocale = Locale(identifier: "pt_BR")
        guard let item = try? await request.mapItems.first else { return nil }

        // `placemark` foi deprecado no iOS 26, mas é o caminho que a Apple ainda indica para cidade e rua.
        let placemark = item.placemark
        let result: RiskAssessment
        if let city = placemark.locality, Self.normalized(city) != "rio de janeiro" {
            result = RiskAssessment(level: .outsideCoverage, approximate: false)
        } else {
            let c = placemark.coordinate
            result = RiskAssessment(level: index.classify(GeoPoint(lat: c.latitude, lon: c.longitude)),
                                    // Sem rua ou sem cidade confirmada: o ponto pode não ser o endereço.
                                    approximate: placemark.thoroughfare == nil || placemark.locality == nil)
        }
        remember(result, for: key)
        return result
    }

    private func remember(_ value: RiskAssessment, for key: String) {
        cache[key] = value
        cacheOrder.append(key)
        if cacheOrder.count > Self.cacheLimit {
            cache[cacheOrder.removeFirst()] = nil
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
