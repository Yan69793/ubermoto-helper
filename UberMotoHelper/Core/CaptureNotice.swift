import Foundation

/// Avisos de que a leitura das ofertas está desligada: texto, identificador e horário.
/// Fica em Core para ser testado sem o serviço de notificações.
///
/// O texto manda encostar antes e não convida a tocar: o aviso se repete, e quem lê está pilotando. Sem "R$" e sem número
/// (regra do banner). Mudou o texto, conferir OfferParser.ownLineMarkers.
enum CaptureNotice {
    static let stoppedTitle = "Captura parou"
    static let stoppedBody = "A leitura das ofertas está desligada. Encoste a moto antes de religar."
    /// Comando "Conferir leitura". A captura pode nem ter sido ligada, então não diz que parou.
    static let checkTitle = "Leitura desligada"
    static let checkBody = "A leitura das ofertas está desligada. Encoste a moto antes de ligar."

    /// Identificador fixo: um aviso novo substitui o anterior em vez de empilhar.
    static let stoppedID = "captura-parou"
    static let checkID = "conferir-leitura"
    /// Duas repetições, e depois silêncio. Cada uma com o seu identificador: com o do aviso, agendar apagaria o aviso.
    /// Em 3 das 4 quedas de dezembro com corrida em andamento, repetir em um minuto cairia com passageiro na garupa.
    private static let repeats: [(id: String, wait: TimeInterval)] = [
        ("captura-parou-repete-dez", 600),
        ("captura-parou-repete-vinte", 1_200),
    ]

    static var allIDs: [String] { [stoppedID] + repeats.map(\.id) + [checkID] }

    struct Item: Equatable, Sendable {
        let id: String
        /// nil = agora.
        let delay: TimeInterval?
    }

    /// O aviso e as repetições, que contam de quando o aviso sai. Vai tudo agendado de uma vez, porque depois da queda o
    /// iOS suspende o app e nenhum código nosso roda para repetir.
    static func schedule(after delay: TimeInterval?) -> [Item] {
        let first = delay.map { max($0, 1) }        // o iOS recusa espera zero
        return [Item(id: stoppedID, delay: first)] + repeats.map { Item(id: $0.id, delay: (first ?? 0) + $0.wait) }
    }
}

/// Quando "Captura parou" tocou ou ainda vai tocar. Fica em disco porque o iOS pode encerrar o app entre o aviso e o
/// comando "Conferir leitura", e os avisos agendados continuam valendo sem ele.
struct StoppedRings {
    private static let pendingKey = "captureStoppedPending"
    private static let lastKey = "captureStoppedRangAt"

    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private var pending: [String: Date] { defaults.dictionary(forKey: Self.pendingKey) as? [String: Date] ?? [:] }

    /// Série nova no lugar da anterior. O que já tocou continua contando.
    func scheduled(after delay: TimeInterval?, now: Date = .now) {
        let times = CaptureNotice.schedule(after: delay).map { ($0.id, now.addingTimeInterval($0.delay ?? 0)) }
        settle(now: now, keeping: Dictionary(uniqueKeysWithValues: times))
    }

    /// Seletor aberto: o aviso que não tinha saído foi cancelado, as repetições não.
    func acknowledged(now: Date = .now) {
        settle(now: now, keeping: pending.filter { $0.key != CaptureNotice.stoppedID && $0.value > now })
    }

    func cleared(now: Date = .now) { settle(now: now, keeping: [:]) }

    func hasUpcoming(now: Date = .now) -> Bool { pending.values.contains { $0 > now } }

    /// Tocou há menos de `window`, ou vai tocar antes disso.
    func isNear(_ now: Date, within window: TimeInterval) -> Bool {
        if let last = lastRing(now: now), now.timeIntervalSince(last) < window { return true }
        return pending.values.contains { $0 > now && $0.timeIntervalSince(now) < window }
    }

    /// Relógio que voltou para trás deixa a hora no futuro: não conta, para não calar o comando.
    private func lastRing(now: Date) -> Date? {
        let saved = defaults.object(forKey: Self.lastKey) as? Date
        return (pending.values + [saved].compactMap { $0 }).filter { $0 <= now }.max()
    }

    private func settle(now: Date, keeping next: [String: Date]) {
        let last = lastRing(now: now)
        defaults.set(last, forKey: Self.lastKey)
        defaults.set(next, forKey: Self.pendingKey)
    }
}
