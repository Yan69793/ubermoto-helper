import Foundation

/// Leitura do erro que o ScreenCaptureKit devolve quando a captura cai ou não sobe.
/// Fica em Core, só com domínio e código, para ser testável sem ScreenCaptureKit.
enum CaptureFailure {

    enum Moment: String, Equatable, Sendable {
        case drop = "queda"             // o stream estava no ar e caiu
        case resume = "religar"         // a tentativa automática não subiu
        case start = "iniciar"          // a subida pelo seletor não subiu
    }

    /// `SCStreamError.Code.userStopped`: a pessoa encerrou a captura pelo controle do sistema.
    static let userStoppedCode = -3817

    private static func isStreamError(_ domain: String) -> Bool { domain.contains("SCStreamError") }

    /// Encerrar pelo sistema é pedido de parar: abrir o app depois não religa a captura sozinho.
    /// As tentativas antigas (3 s depois da queda e no desbloqueio) seguem iguais até a telemetria mostrar
    /// qual código o bloqueio de tela devolve: se for este mesmo, cortá-las mataria o religamento.
    static func isUserStop(domain: String, code: Int) -> Bool {
        isStreamError(domain) && code == userStoppedCode
    }

    /// Nunca leva a mensagem do erro, só domínio e código.
    static func label(domain: String, code: Int) -> String {
        guard isStreamError(domain) else { return MapLookupOutcome.label(domain: domain, code: code) }
        return "SCStream \(code)" + (code == userStoppedCode ? " encerrada pelo sistema a pedido" : "")
    }
}

/// Religar ao abrir o app. Com a captura caída o iOS suspende o app, e num iPhone sem código o aviso de
/// desbloqueio não chega: abrir o app é o único momento garantido para tentar de novo.
enum ResumePolicy {
    /// Queda mais velha que isso é fim de turno: o motorista liga de novo pelo botão.
    static let maxDropAge: TimeInterval = 1_800

    static func allowsOnOpen(droppedAt: Date?, byUser: Bool, now: Date) -> Bool {
        guard let droppedAt, !byUser else { return false }
        let age = now.timeIntervalSince(droppedAt)
        return age >= 0 && age < maxDropAge
    }
}
