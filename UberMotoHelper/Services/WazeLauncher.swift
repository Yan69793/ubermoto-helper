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

    /// A geocodificação da Apple não tem prazo próprio. Passou disto, o Waze abre na busca por texto.
    static let lookupDeadline: TimeInterval = 8

    /// Primeira resposta que chegar: a de `work` ou nil no fim do prazo. Não usa TaskGroup, que esperaria
    /// `work` terminar mesmo depois do prazo.
    static func answer<T: Sendable>(within seconds: TimeInterval,
                                    _ work: @escaping @MainActor () async -> T?) async -> T? {
        let once = Once<T>()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            Task { @MainActor in once.finish(await work()) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                once.finish(nil)
            }
        }
    }

    @MainActor
    private final class Once<T: Sendable> {
        var continuation: CheckedContinuation<T?, Never>?
        func finish(_ value: T?) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }

    // Cada cartão tem seu próprio ciclo de vida. Só o último toque pode abrir outro app.
    private static var latestRequest: UUID?

    static func open(address: String?) async -> Outcome {
        guard let address, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failed }
        let requestID = UUID()
        latestRequest = requestID
        defer { if latestRequest == requestID { latestRequest = nil } }
        let point = await answer(within: lookupDeadline) { await RiskCheckService.shared.coordinate(for: address) }
        guard latestRequest == requestID, !Task.isCancelled, UIApplication.shared.applicationState == .active else { return .failed }
        let precise = point.flatMap { $0.approximate ? nil : WazeLink.navigate(latitude: $0.latitude, longitude: $0.longitude) }
        if let url = precise {
            return await UIApplication.shared.open(url) ? .opened : .failed
        }
        // Endereço aproximado ou não achado: busca por texto, com o Waze mesmo resolvendo o lugar.
        guard let url = WazeLink.search(address: address) else { return .failed }
        return await UIApplication.shared.open(url) ? .openedBySearch : .failed
    }
}
