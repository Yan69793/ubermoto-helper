import Foundation
import UIKit

/// Abre o Waze para um endereço lido da oferta. Só roda por toque do motorista: o app em segundo plano
/// não consegue abrir outro app no iOS, e abrir sozinho seria agir no lugar dele (regra de produto, o
/// app é passivo).
@MainActor
enum WazeLauncher {

    enum Outcome: Equatable {
        /// Waze aberto já com a coordenada e `navigate=yes`.
        case opened
        /// Waze aberto na busca por texto: a Apple não achou o ponto ou o ponto é aproximado. O motorista
        /// confere o destino no Waze antes de iniciar.
        case openedBySearch
        /// Sem endereço lido, sem como montar o link, ou o iOS recusou abrir.
        case failed
    }

    static func open(address: String?) async -> Outcome {
        guard let address, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed }
        let point = await RiskCheckService.shared.coordinate(for: address)
        let precise = point.flatMap { $0.approximate ? nil : WazeLink.navigate(latitude: $0.latitude, longitude: $0.longitude) }
        if let url = precise {
            return await UIApplication.shared.open(url) ? .opened : .failed
        }
        // Endereço aproximado ou não achado: busca por texto, com o Waze mesmo resolvendo o lugar.
        guard let url = WazeLink.search(address: RiskCheckService.query(for: address)) else { return .failed }
        return await UIApplication.shared.open(url) ? .openedBySearch : .failed
    }
}
