import Foundation

/// Episódios de queda da captura, para a telemetria (pesquisa de 10/12/2026). Struct pura, testável.
///
/// Tempo cego = captura caída com a tela em uso. O difícil é separar isso de tela bloqueada:
/// - com senha, o iOS avisa bloqueio e desbloqueio, mas o app pode estar suspenso e perder os avisos;
/// - sem senha, não há aviso nenhum.
/// Regra conservadora (3ª e 4ª revisões de 10/12): só entra no tempo cego a volta que chega até
/// `shortEpisode` depois do início medido, e só se esse início for um desbloqueio observado ou, num
/// iPhone com senha conhecida, a própria queda sem bloqueio no meio. Episódio mais longo pode ter
/// bloqueio perdido no meio (app suspenso não recebe os avisos) e vai para "não verificado", com
/// contagem e duração à parte.
struct DropTracker: Equatable {

    /// Até isso, uma queda com a tela em uso num iPhone com senha conta mesmo sem desbloqueio observado.
    static let shortEpisode: TimeInterval = 60

    private(set) var isOpen = false
    private var blindSince: Date?
    private var sawLock = false
    private var sawUnlock = false

    init() {}

    /// A captura caiu sem o motorista pedir. `unlocked` = dados protegidos disponíveis naquele instante.
    /// Devolve false se já havia queda aberta (a nova queda não abre outro episódio).
    @discardableResult
    mutating func drop(at now: Date, unlocked: Bool) -> Bool {
        guard !isOpen else { return false }
        isOpen = true
        sawLock = !unlocked
        sawUnlock = false
        blindSince = unlocked ? now : nil
        return true
    }

    /// Aviso de bloqueio: a tela apagada não é tempo cego.
    mutating func locked() {
        guard isOpen else { return }
        sawLock = true
        blindSince = nil
    }

    /// Aviso de desbloqueio: o tempo cego recomeça daqui, mesmo que já houvesse início.
    mutating func unlocked(at now: Date) {
        guard isOpen else { return }
        sawUnlock = true
        blindSince = now
    }

    /// A captura voltou. `passcodeKnown` = o aviso de bloqueio já chegou alguma vez neste iPhone.
    mutating func back(at now: Date, automatic: Bool, passcodeKnown: Bool) -> CaptureEvent? {
        guard isOpen else { return nil }
        let measured = blindSince.map { now.timeIntervalSince($0) }
        let anchored = sawUnlock || (passcodeKnown && !sawLock)
        let trusted = anchored && (measured ?? .infinity) < Self.shortEpisode
        close()
        if trusted, let measured {
            return .captureBack(blindSeconds: measured, automatic: automatic)
        }
        return .captureBackUnverified(seconds: measured ?? 0, automatic: automatic)
    }

    /// Parar explícito com queda aberta, ou app reaberto com queda que ficou aberta.
    mutating func abandon() -> CaptureEvent? {
        guard isOpen else { return nil }
        close()
        return .dropAbandoned
    }

    private mutating func close() {
        isOpen = false
        blindSince = nil
        sawLock = false
        sawUnlock = false
    }
}
