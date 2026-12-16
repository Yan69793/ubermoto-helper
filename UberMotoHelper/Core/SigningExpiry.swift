import Foundation

/// Validade da assinatura do app. Com conta gratuita ela dura 7 dias, e vencida o app nem abre para avisar.
enum SigningExpiry {

    /// `embedded.mobileprovision` é um envelope assinado com um plist legível dentro.
    static func expiration(inProfile data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                from: data.subdata(in: start.lowerBound..<end.upperBound), options: [], format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }

    struct Reminder: Equatable {
        let id: String
        let date: Date
        let title: String
    }

    /// Sem algarismo no texto, pela mesma regra do banner de oferta.
    private static let plan: [(id: String, hours: Double, title: String)] = [
        ("assinatura-dois-dias", 48, "Assinatura do app vence em dois dias"),
        ("assinatura-um-dia", 24, "Assinatura do app vence em um dia"),
        ("assinatura-horas", 3, "Assinatura do app vence em poucas horas"),
    ]

    static var reminderIDs: [String] { plan.map(\.id) }

    /// Só os que ainda estão no futuro.
    static func reminders(expiration: Date, now: Date) -> [Reminder] {
        plan.compactMap { step in
            let date = expiration.addingTimeInterval(-step.hours * 3_600)
            return date > now ? Reminder(id: step.id, date: date, title: step.title) : nil
        }
    }
}
