import Foundation

/// O que impede o aviso de oferta de chegar. Sem isto o app dizia "Captura ligada" com a notificação negada.
enum NotificationProblem: Equatable, Sendable {
    case denied, noBanner, noSound

    /// `authorized` nil = o iPhone ainda não perguntou. `wantsSound` = som ligado em Ajustes do app.
    static func evaluate(authorized: Bool?, banner: Bool, sound: Bool, wantsSound: Bool) -> NotificationProblem? {
        guard let authorized else { return nil }
        if !authorized { return .denied }
        if !banner { return .noBanner }
        return wantsSound && !sound ? .noSound : nil
    }

    var message: String {
        switch self {
        case .denied: "Notificações negadas. Nenhum aviso de oferta vai chegar."
        case .noBanner: "As faixas de notificação estão desligadas. O aviso não aparece por cima do Uber."
        case .noSound: "O som das notificações está desligado no iPhone."
        }
    }
}
