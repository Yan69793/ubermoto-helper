import Foundation
import UserNotifications

/// Notificação local com o resumo da oferta. Notificação do iOS não aceita cor de fundo,
/// então a cor vai num marcador colorido no título; dentro do app o cartão usa a cor de verdade.
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {

    static let shared = NotificationService()

    func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // O corpo tem o endereço do passageiro. Com "Mostrar pré-visualizações: Quando desbloqueado"
        // (Ajustes > Notificações), a tela bloqueada mostra só este texto.
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "Oferta analisada", options: [])
        ])
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static let category = "oferta"

    func notify(_ a: OfferAnalysis, sound: Bool) {
        let content = UNMutableNotificationContent()
        let marker: String = switch a.verdict {
        case .green: "🟢"
        case .yellow: "🟡"
        case .red: "🔴"
        }
        // REGRA: nenhum texto desta notificação leva "R$" nem "<número> km".
        // O banner aparece por cima do Uber e entra na captura. Se o OCR quebrar uma linha do banner,
        // um "R$ 9,50" solto viraria tarifa e um "6,3 km" solto viraria perna da corrida.
        // Os valores vão em reais sem símbolo. Se mudar o texto, conferir OfferParser.ownLineMarkers.
        content.title = a.offer.pickupUnknown
            ? "\(marker) \(a.verdict.label) · busca não informada"
            : "\(marker) \(a.verdict.label) · busca custa \(a.pickupCost.plainBRL)"
        var body = "\(a.revenuePerKm.plainBRL)/km total · lucro \(a.profit.plainBRL)"
        if let h = a.grossPerHour { body += " · \(h.plainBRL)/h" }
        // Destino no corpo: a notificação fica na Central e continua consultável depois do aceite,
        // quando o Uber já escondeu o endereço. Limpo de "R$" e de "<n> km/m" pela mesma regra acima.
        if let destination = a.offer.destinationAddress {
            body += "\nDestino final: \(Self.bannerSafe(destination))"
        }
        content.body = body
        // Som opcional. Com o iPhone no silencioso, o som vira vibração.
        content.sound = sound ? .default : nil
        // .timeSensitive exige a capability Time Sensitive Notifications; sem ela cai para .active em silêncio.
        content.interruptionLevel = a.verdict == .red ? .passive : .active
        content.threadIdentifier = "ofertas"
        content.categoryIdentifier = Self.category

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // "R$", "RS" antes de número (o parser lê "RS 040" como R$) e "<n> km/m".
    private static let unsafeTokens = try! NSRegularExpression(
        pattern: #"R\s?\$|\bRS\s?(?=\d)|\b(\d+(?:[.,]\d+)?)\s*(km|Km|KM|m)\b"#)

    /// Tira do texto o que o parser leria como tarifa ou distância, caso o banner seja capturado.
    static func bannerSafe(_ text: String) -> String {
        unsafeTokens.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                              withTemplate: "$1")
    }

    // Mostra o banner mesmo com o app em primeiro plano.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

extension Double {
    /// "0,48", sem símbolo de moeda. Só para texto que pode ser capturado pela própria tela.
    var plainBRL: String { br(2) }
}
