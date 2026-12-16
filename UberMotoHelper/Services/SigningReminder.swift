import Foundation
import UserNotifications

/// Avisa antes de a assinatura vencer. Lê a validade do próprio app, sem rede e sem conta.
enum SigningReminder {

    static let body = "Renove pelo Sideloadly no computador. Com a assinatura do app vencida, ele não abre."

    /// nil no simulador, ou se o perfil não vier dentro do app.
    static let expiration: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return SigningExpiry.expiration(inProfile: data)
    }()

    /// Refeito a cada abertura: reinstalar troca a validade, e os avisos da anterior não valem mais.
    static func schedule(now: Date = .now) {
        guard let expiration else { return }
        let requests = SigningExpiry.reminders(expiration: expiration, now: now).map { reminder in
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = body
            content.sound = .default
            let wait = max(1, reminder.date.timeIntervalSince(now))
            return UNNotificationRequest(identifier: reminder.id, content: content,
                                         trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false))
        }
        NotificationService.shared.perform { center in
            center.removePendingNotificationRequests(withIdentifiers: SigningExpiry.reminderIDs)
            requests.forEach { center.add($0) }
        }
    }
}
