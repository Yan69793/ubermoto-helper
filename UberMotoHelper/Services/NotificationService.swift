import Foundation
import UserNotifications

/// O que os avisos de leitura desligada pedem à Central do iOS. Existe para o teste provar o que fica agendado e o que sai.
protocol NoticeCenter: AnyObject {
    /// `done` recebe se o iOS aceitou.
    func schedule(_ request: UNNotificationRequest, done: (@Sendable (Bool) -> Void)?)
    func cancel(_ ids: [String])
    func withdraw(_ ids: [String])
}

extension UNUserNotificationCenter: NoticeCenter {
    func schedule(_ request: UNNotificationRequest, done: (@Sendable (Bool) -> Void)?) {
        add(request) { error in done?(error == nil) }
    }
    func cancel(_ ids: [String]) { removePendingNotificationRequests(withIdentifiers: ids) }
    func withdraw(_ ids: [String]) { removeDeliveredNotifications(withIdentifiers: ids) }
}

/// Notificação local com o resumo da oferta. Notificação do iOS não aceita cor de fundo,
/// então a cor vai num marcador colorido no título; dentro do app o cartão usa a cor de verdade.
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {

    static let shared = NotificationService()

    /// Toque na notificação "Captura parou". Chamado na main thread.
    var onRestartTapped: (@MainActor () -> Void)?
    /// Botão "Aceitei" da notificação de oferta, com o uid do registro. Chamado na main thread.
    var onAcceptTapped: (@MainActor (UUID) -> Void)?
    /// A fila de corridas mudou por um botão da notificação. Chamado na main thread.
    var onQueueChanged: (@MainActor () -> Void)?
    static let acceptAction = "aceitei"
    static let pinnedCategory = "corridas-guardadas"
    static let pinnedID = "corridas-guardadas"
    static let destinationCategory = "destino-oferta"
    static let pinCurrent = "fixar-atual"
    static let pinNext = "fixar-proxima"
    static let riskCategory = "risco"

    /// Toda escrita no serviço de notificações do iOS passa por aqui. Remover e agendar são chamadas que esperam
    /// resposta de outro processo, sem prazo: na thread principal, um serviço lento congela o app (CI de 16/12,
    /// 324 s parado em `showPinned` ao abrir). Fila única, para remover e agendar continuarem em ordem.
    var perform: (@escaping @Sendable (UNUserNotificationCenter) -> Void) -> Void =
        NotificationService.outbox(on: DispatchQueue(label: "ubermoto.notificacoes", qos: .userInitiated))

    /// Só o teste preenche. nil = a Central do iOS.
    var noticeCenter: (any NoticeCenter)?

    /// Horários de "Captura parou", para o comando "Conferir leitura" e o botão de encerrar da aba Monitor.
    var stoppedRings = StoppedRings()

    private func withNoticeCenter(_ work: @escaping @Sendable (any NoticeCenter) -> Void) {
        perform { [noticeCenter] center in work(noticeCenter ?? center) }
    }

    static func outbox(on queue: DispatchQueue) -> (@escaping @Sendable (UNUserNotificationCenter) -> Void) -> Void {
        { work in queue.async { work(.current()) } }
    }

    /// Precisa rodar no lançamento do app: o toque numa notificação só chega se o delegate já estiver posto.
    /// Por isso o delegate fica na hora, e só as categorias vão para a fila, antes de qualquer aviso.
    func installDelegate() {
        UNUserNotificationCenter.current().delegate = self
        Task.detached(priority: .utility) { MotoTone.prepare() }
        // O corpo tem o endereço do passageiro. Com "Mostrar pré-visualizações: Quando desbloqueado"
        // (Ajustes > Notificações), a tela bloqueada mostra só este texto.
        let categories: Set<UNNotificationCategory> = [
            UNNotificationCategory(identifier: Self.destinationCategory, actions: [
                UNNotificationAction(identifier: Self.pinNext, title: "Fixar próxima", options: [.authenticationRequired]),
                UNNotificationAction(identifier: Self.pinCurrent, title: "Fixar atual", options: [.authenticationRequired])
            ], intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: "Oferta analisada", options: []),
            UNNotificationCategory(identifier: Self.category,
                                   actions: [],
                                   intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "Oferta analisada", options: []),
            UNNotificationCategory(identifier: Self.pinnedCategory, actions: [], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "Corridas guardadas", options: []),
            UNNotificationCategory(identifier: Self.captureCategory, actions: [], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.riskCategory, actions: [], intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: "Área mapeada", options: [])
        ]
        perform { $0.setNotificationCategories(categories) }
    }

    func requestAuthorization() async -> Bool {
        installDelegate()
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Só lê os Ajustes do iPhone, não pede nada.
    func currentProblem() async -> NotificationProblem? {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let authorized: Bool? = switch settings.authorizationStatus {
        case .notDetermined: nil
        case .denied: false
        default: true
        }
        return .evaluate(authorized: authorized,
                         banner: settings.alertSetting == .enabled && settings.alertStyle != .none,
                         sound: settings.soundSetting == .enabled, wantsSound: SettingsStore.soundEnabled)
    }

    static let category = "oferta"
    static let captureCategory = "captura"

    /// Aviso de que a leitura parou e não religou sozinha, com as duas repetições (`CaptureNotice`).
    /// `after` = agenda no sistema (sai mesmo com o app suspenso). nil = agora.
    /// Chamar de novo troca a série inteira: as repetições recomeçam a contar do aviso novo.
    func notifyCaptureStopped(after delay: TimeInterval? = nil) {
        stoppedRings.scheduled(after: delay)
        let requests = Self.captureStoppedRequests(after: delay)
        withNoticeCenter { center in requests.forEach { center.schedule($0, done: nil) } }
    }

    static func captureStoppedRequests(after delay: TimeInterval?) -> [UNNotificationRequest] {
        let content = readingContent(title: CaptureNotice.stoppedTitle, body: CaptureNotice.stoppedBody)
        return CaptureNotice.schedule(after: delay).map { item in
            let trigger = item.delay.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }
            return UNNotificationRequest(identifier: item.id, content: content, trigger: trigger)
        }
    }

    /// Comando "Conferir leitura". Devolve se o iOS aceitou o aviso, e só volta depois da resposta: terminado o comando,
    /// o iOS pode suspender o app com o aviso ainda na fila.
    func notifyReadingOff() async -> Bool {
        let request = UNNotificationRequest(identifier: CaptureNotice.checkID, content: Self.readingOffContent(), trigger: nil)
        return await withCheckedContinuation { done in
            withNoticeCenter { $0.schedule(request) { done.resume(returning: $0) } }
        }
    }

    static func readingOffContent() -> UNMutableNotificationContent {
        readingContent(title: CaptureNotice.checkTitle, body: CaptureNotice.checkBody)
    }

    /// O toque abre o seletor de tela (`captureCategory`).
    private static func readingContent(title: String, body: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = MotoTone.stopped.notification      // o som padrão é o do VALE quando o tom próprio está desligado
        content.interruptionLevel = .active
        content.categoryIdentifier = captureCategory
        content.threadIdentifier = "captura"               // as repetições ficam juntas na Central
        return content
    }

    static let ocrStuckID = "leitor-travado"

    /// O Vision parou de responder: enquanto isso nenhuma oferta é avisada, e só reabrir o app resolve.
    /// Sem dígito, sem "R$" e sem "km" (regra do banner). Linhas casam com OfferParser.ownLineMarkers.
    func notifyOCRStuck() {
        let request = UNNotificationRequest(identifier: Self.ocrStuckID, content: Self.ocrStuckContent(), trigger: nil)
        perform { $0.add(request) }
    }

    static func ocrStuckContent() -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Leitura travada"
        content.body = "O leitor de texto do iPhone parou de responder. Feche o app e abra de novo."
        content.sound = MotoTone.stopped.notification      // o mesmo da captura parada: nos dois nenhuma oferta é lida
        content.interruptionLevel = .active
        return content
    }

    /// Proximidade fica apenas no cartão.
    /// Regra do banner mais rígida que a da oferta: nenhum dígito, porque nome de área pode ter número
    /// e o banner capturado não pode virar tarifa nem perna. Título casa com OfferParser.ownLineMarkers.
    func notifyRisk(_ risk: RiskAssessment, sound: Bool, accepted: Bool = false) {
        let name: String, bairro: String, title: String
        switch risk.level {
        case .inside(let n, let b): (name, bairro, title) = (n, b, Self.riskTitle(accepted: accepted))
        case .near: return
        case .clear, .outsideCoverage: return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        // "Área mapeada:" na frente marca a linha como do próprio app se o banner for capturado.
        var body = "Área mapeada: " + Self.withoutDigits(bairro.isEmpty || bairro == name ? name : "\(name), \(bairro)")
        if risk.approximate { body += "\nEndereço aproximado, sem número confirmado." }
        content.body = body
        content.sound = sound ? MotoTone.area.notification : nil      // sai logo depois da oferta e não pode soar como VALE
        content.interruptionLevel = .active
        content.threadIdentifier = "ofertas"
        content.categoryIdentifier = Self.riskCategory
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        perform { $0.add(request) }
    }

    /// `accepted` = corrida já aceita, para o aviso não parecer da oferta que está na tela.
    static func riskTitle(accepted: Bool) -> String {
        accepted ? "Corrida aceita, destino em área mapeada" : "Destino em área mapeada"
    }

    /// Alerta do trajeto. `excludingZone` = a área do destino, que já foi avisada. Mesma regra do banner:
    /// nenhum dígito (por isso "e outras" no lugar de uma contagem). Título e linhas casam com
    /// OfferParser.ownLineMarkers ("rota passa", "área de risco", "rota alternativa", "endereço aproximado").
    func notifyRoute(_ route: RouteAssessment, excluding zone: (name: String, bairro: String)?, sound: Bool,
                     accepted: Bool = false) {
        guard !route.approximate, let banner = Self.routeBanner(route, excluding: zone, accepted: accepted) else { return }
        let content = UNMutableNotificationContent()
        content.title = banner.title
        content.body = banner.body
        content.sound = sound ? MotoTone.area.notification : nil
        content.interruptionLevel = .active
        content.threadIdentifier = "ofertas"
        content.categoryIdentifier = Self.riskCategory
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        perform { $0.add(request) }
    }

    /// Texto do alerta de rota, puro para teste. nil = nada a avisar (rota limpa ou só a área do destino).
    /// A área do destino é excluída por nome E bairro: homônima em outro bairro continua avisando.
    static func routeBanner(_ route: RouteAssessment,
                            excluding zone: (name: String, bairro: String)?,
                            accepted: Bool = false) -> (title: String, body: String)? {
        let hits = route.primary.hits.filter { $0.inside && !(zone != nil && $0.name == zone?.name && $0.bairro == zone?.bairro) }
        guard !hits.isEmpty else { return nil }
        // Sem dígito, sem vazio e sem repetição ("Vila 1" e "Vila 2" viram a mesma "Vila").
        var seen = Set<String>()
        let all = hits.map { withoutDigits($0.name) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        let shown = Array(all.prefix(3))
        var body = "Área mapeada: " + (shown.isEmpty ? "comunidade mapeada" : shown.joined(separator: ", "))
        if all.count > shown.count { body += " e outras" }
        if !route.notes.isEmpty { body += "\n" + route.notes }
        if route.approximate { body += "\nEndereço aproximado: a Apple só achou o bairro." }
        let title = accepted ? "Corrida aceita, rota passa por área mapeada" : "Rota passa por área mapeada"
        return (title, body)
    }

    static func withoutDigits(_ text: String) -> String {
        bannerSafe(text).filter { !$0.isNumber }
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Um aviso só, trocado no lugar, sem som e sem banner: o motorista puxa a Central por cima do Uber e lê o
    /// destino guardado sem trocar de app. Nenhum texto daqui confirma aceite na plataforma.
    @MainActor
    func showPinned(current: String?, next: String?) {
        guard let notice = Self.pinnedNotice(current: current, next: next) else {
            perform { center in
                center.removePendingNotificationRequests(withIdentifiers: [Self.pinnedID])
                center.removeDeliveredNotifications(withIdentifiers: [Self.pinnedID])
            }
            return
        }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.interruptionLevel = .passive
        content.threadIdentifier = "corridas"
        content.categoryIdentifier = Self.pinnedCategory
        let request = UNNotificationRequest(identifier: Self.pinnedID, content: content, trigger: nil)
        perform { $0.add(request) }
    }

    /// A próxima vem primeiro: é a que o Uber esconde. Linhas casam com OfferParser.ownLineMarkers.
    static func pinnedNotice(current: String?, next: String?) -> (title: String, body: String)? {
        var lines: [String] = []
        if let next { lines.append("Destino final da próxima: " + bannerSafe(next)) }
        if let current { lines.append("Destino final da atual: " + bannerSafe(current)) }
        return lines.isEmpty ? nil : ("Corridas guardadas", lines.joined(separator: "\n"))
    }

    /// A captura voltou ou o motorista parou: tira os avisos da Central e cancela tudo que estava agendado.
    func clearCaptureStopped() {
        stoppedRings.cleared()
        withNoticeCenter { center in
            center.cancel(CaptureNotice.allIDs)
            center.withdraw(CaptureNotice.allIDs)
        }
    }

    /// O motorista abriu o seletor: o que já saiu foi atendido. As repetições continuam agendadas até a captura ligar,
    /// porque sair do seletor sem escolher deixa a leitura desligada.
    func acknowledgeCaptureStopped() {
        stoppedRings.acknowledged()
        withNoticeCenter { center in
            center.cancel([CaptureNotice.stoppedID])
            center.withdraw(CaptureNotice.allIDs)
        }
    }

    /// O que um toque na notificação pede ao app. Separado para ser testado sem `UNNotificationResponse`.
    enum TapRoute: Equatable {
        case pin(UUID, next: Bool)
        case accept(UUID)
        case restartCapture
        case none
    }

    static func route(action: String, category: String, userInfo: [AnyHashable: Any]) -> TapRoute {
        if category == destinationCategory, action == pinCurrent || action == pinNext,
           let raw = userInfo["recordUID"] as? String, let uid = UUID(uuidString: raw),
           let timestamp = userInfo["created"] as? Double {
            let age = Date.now.timeIntervalSince1970 - timestamp
            guard age >= 0, age < DestinationQueue.lifetime(hours: SettingsStore.addressRetentionHours) else { return .none }
            return .pin(uid, next: action == pinNext)
        }
        if action == acceptAction, let raw = userInfo["recordUID"] as? String, let uid = UUID(uuidString: raw) {
            return .accept(uid)
        }
        if category == captureCategory, action == UNNotificationDefaultActionIdentifier { return .restartCapture }
        return .none
    }

    // Versão com completion handler, chamado SEMPRE na main thread. A versão `async` deste método terminava
    // numa thread do pool do Swift Concurrency, e o UIKit aborta o app quando a conclusão não chega pela
    // main thread (crashes de 07/12 23:36 e 08/12 07:49, NSAssertionHandler em
    // -[UIApplication _performBlockAfterCATransactionCommitSynchronizes:]).
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        let route = Self.route(action: response.actionIdentifier, category: content.categoryIdentifier,
                               userInfo: content.userInfo)
        let readAt = (content.userInfo["created"] as? Double).map(Date.init(timeIntervalSince1970:))
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                switch route {
                case .pin(let uid, let next):
                    DestinationQueue.pin(uid, next: next, readAt: readAt)
                    self.onQueueChanged?()
                case .accept(let uid): self.onAcceptTapped?(uid)
                case .restartCapture: self.onRestartTapped?()
                case .none: break
                }
            }
            completionHandler()
        }
    }

    /// `recordUID` = registro do histórico desta oferta. Sem ele (teste manual), o botão "Aceitei" não aparece.
    func notify(_ a: OfferAnalysis, sound: Bool, recordUID: UUID? = nil) {
        let request = UNNotificationRequest(identifier: recordUID?.uuidString ?? UUID().uuidString,
                                            content: Self.offerContent(a, sound: sound, recordUID: recordUID), trigger: nil)
        perform { $0.add(request) }
    }

    /// Toda oferta aparece na tela, inclusive a vermelha: silêncio não pode ser confundido com captura parada.
    /// Som só na verde, para ele não precisar olhar quando não vale.
    static func offerContent(_ a: OfferAnalysis, sound: Bool, recordUID: UUID?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        let banner = Self.offerBanner(a, compact: UserDefaults.standard.object(forKey: SettingsKeys.compactMoto) as? Bool ?? true,
                                      decisionFirst: UserDefaults.standard.bool(forKey: SettingsKeys.decisionFirstNotice))
        content.title = banner.title
        var body = banner.body
        if let range = a.chained?.addedPerHour {
            body += "\nLíquido/h encadeada, de \(range.lowerBound.plainBRL) a \(range.upperBound.plainBRL)"
        }
        if let reference = FoodHistory.estimate(a.offer) { body += "\n" + reference }
        // Destino no corpo: a notificação fica na Central e continua consultável depois do aceite,
        // quando o Uber já escondeu o endereço. Limpo de "R$" e de "<n> km/m" pela mesma regra acima.
        if recordUID != nil, let destination = a.offer.destinationAddress {
            body += "\nDestino final: \(Self.bannerSafe(destination))"
        }
        content.body = body
        // Som opcional. Com o iPhone no silencioso, o som vira vibração.
        let audible = sound && a.verdict == .green
        content.sound = audible ? .default : nil
        if audible && UserDefaults.standard.bool(forKey: "motoDistinctSounds") {
            content.sound = MotoTone.select(a).notification
        }
        // .passive não mostra banner. .timeSensitive exige a capability Time Sensitive Notifications; sem ela cai para .active em silêncio.
        content.interruptionLevel = .active
        content.threadIdentifier = "ofertas"
        if let recordUID {
            // Sem "Fixar" na Lalamove: a fila acompanha o painel do Uber, que encerraria a corrida errada.
            content.categoryIdentifier = a.offer.destinationAddress == nil || a.offer.isLalamove ? Self.category : Self.destinationCategory
            content.userInfo = ["recordUID": recordUID.uuidString, "created": Date.now.timeIntervalSince1970]
        } else {
            content.categoryIdentifier = "oferta-teste"   // sem categoria registrada: sem botão "Aceitei"
        }
        return content
    }

    /// Texto do aviso da oferta, sem a corrida encadeada nem o endereço. O título é só a decisão, para ser lido
    /// de relance na moto (pedido de 22/12). Os números ficam no corpo.
    ///
    /// REGRA: nenhum texto daqui leva "R$" nem "<número> km". O banner aparece por cima do Uber e entra na captura.
    /// Se o OCR quebrar uma linha dele, um "R$ 9,50" solto viraria tarifa e um "6,3 km" solto viraria perna da corrida.
    /// Os valores vão em reais sem símbolo. Se mudar o texto, conferir OfferParser.isOwnLine.
    static func offerBanner(_ a: OfferAnalysis, compact: Bool, decisionFirst: Bool) -> (title: String, body: String) {
        let title: String = switch a.verdict {
        case .green: "🟢 VALE"
        case .yellow: "🟡 NO LIMITE"
        case .red: "🔴 NÃO VALE"
        }
        let pickup = a.offer.pickupUnknown ? "busca não informada"
            : "busca custa \(a.offer.isLalamove ? "cerca de " : "")\(a.pickupCost.plainBRL)"
        // "por km", e não "/km": sem a barra, o OCR leria "1,63 km" como distância.
        let perKm = decisionFirst ? "\(a.revenuePerKm.plainBRL) por km" : "\(a.revenuePerKm.plainBRL)/km total"
        var numbers: [String]
        if let h = a.profitPerHour {
            numbers = ["Líquido/h \(h.plainBRL)", "lucro \(a.profit.plainBRL)", pickup]
            if decisionFirst || !compact { numbers.insert(perKm, at: 1) }
        } else {
            numbers = ["Parcial por km", perKm, "lucro \(a.profit.plainBRL)", pickup]
        }
        var lines = [numbers.joined(separator: ", ")]
        if decisionFirst, let bairro = RideTiming.bairro(in: a.offer.destinationAddress) {
            lines.append("Bairro do destino: \(bairro)")
        }
        // O motivo da cor vem antes dos números: o banner corta o fim do texto.
        return (title, (a.reasons.map(\.label) + lines).joined(separator: "\n"))
    }

    func removeDeliveredOffers(for uids: [UUID]) {
        guard !uids.isEmpty else { return }
        let ids = Set(uids.map(\.uuidString))
        perform { center in
            center.removeDeliveredNotifications(withIdentifiers: Array(ids))
            // Versões anteriores usavam um identificador aleatório, mas já gravavam o UID em userInfo.
            center.getDeliveredNotifications { delivered in
                let legacy = delivered.compactMap { notification -> String? in
                    let request = notification.request
                    guard [Self.category, Self.destinationCategory].contains(request.content.categoryIdentifier),
                          let uid = request.content.userInfo["recordUID"] as? String,
                          ids.contains(uid), request.identifier != uid else { return nil }
                    return request.identifier
                }
                if !legacy.isEmpty {
                    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: legacy)
                }
            }
        }
    }

    // "R$", "RS" antes de número (o parser lê "RS 040" como R$) e "<n> km/m".
    private static let unsafeTokens = try! NSRegularExpression(
        pattern: #"R\s?\$|\bRS\s?(?=\d)|\b(\d+(?:[.,]\d+)?)\s*(km|Km|KM|m)\b"#)

    /// Tira do texto o que o parser leria como tarifa ou distância, caso o banner seja capturado.
    static func bannerSafe(_ text: String) -> String {
        unsafeTokens.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                              withTemplate: "$1")
    }

    // Mostra o banner mesmo com o app em primeiro plano. Também com completion handler na main thread,
    // pelo mesmo motivo do `didReceive`.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { completionHandler([.banner, .sound, .list]) }
    }
}

extension Double {
    /// "0,48", sem símbolo de moeda. Só para texto que pode ser capturado pela própria tela.
    var plainBRL: String { br(2) }
}
