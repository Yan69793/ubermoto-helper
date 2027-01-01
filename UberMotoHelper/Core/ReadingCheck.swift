import Foundation

/// Comando "Conferir leitura" do app Atalhos, disparado quando o Uber Driver abre. Avisa se a leitura estiver desligada,
/// inclusive quando ela nunca foi ligada, caso em que nenhuma queda avisa.
@MainActor
final class ReadingCheck {

    static let shared = ReadingCheck()
    /// Trocar do Waze para a Uber também conta como abrir. Vale também em torno de "Captura parou", que diz a mesma coisa:
    /// dois sons seguidos só distraem quem está pilotando.
    nonisolated static let cooldown: TimeInterval = 600
    private static let warnedKey = "readingCheckWarnedAt"

    /// Padrão `false`: processo aberto pelo iOS só para o comando não tem captura.
    var isReading: @MainActor () -> Bool = { false }

    private let defaults: UserDefaults
    private let wait: @MainActor () async throws -> Void

    /// `wait` = espera antes de conferir. Com a captura subindo ou religando quando a Uber abre, o estado do primeiro
    /// instante estaria errado.
    init(defaults: UserDefaults = .standard,
         wait: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(3)) }) {
        self.defaults = defaults
        self.wait = wait
    }

    /// `warn` devolve se o iOS aceitou o aviso. Recusado não gasta a janela.
    func run(clock: () -> Date = { Date() }, warn: @MainActor () async -> Bool) async {
        guard (try? await wait()) != nil, !isReading() else { return }
        let now = clock()
        let last = defaults.object(forKey: Self.warnedKey) as? Date
        guard Self.canWarn(last: last, now: now),
              !StoppedRings(defaults: defaults).isNear(now, within: Self.cooldown) else { return }
        defaults.set(now, forKey: Self.warnedKey)       // antes de avisar: dois disparos juntos não avisam duas vezes
        if await !warn() { defaults.set(last, forKey: Self.warnedKey) }
    }

    /// Relógio que volta para trás não pode calar o aviso.
    nonisolated static func canWarn(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return !(0..<cooldown).contains(now.timeIntervalSince(last))
    }
}
