import Foundation
import Observation
import SwiftData
import UIKit

/// uids marcados como aceitos enquanto o banco ainda não estava aberto. Sobrevive a o app ser encerrado.
enum PendingAccepts {
    private static let key = "pendingAcceptedUIDs"

    static func add(_ uid: UUID) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !list.contains(uid.uuidString) { list.append(uid.uuidString) }
        UserDefaults.standard.set(Array(list.suffix(50)), forKey: key)
    }

    static func drain() -> [UUID] {
        let list = UserDefaults.standard.stringArray(forKey: key) ?? []
        UserDefaults.standard.removeObject(forKey: key)
        return list.compactMap(UUID.init(uuidString:))
    }
}

/// Liga captura -> processador -> cálculo -> notificação -> histórico. É o único estado que as views observam.
@MainActor
@Observable
final class MonitorController {

    /// Serviços chamados depois que uma oferta é lida. Os padrões são os serviços reais; a costura permite
    /// testar respostas que chegam depois de Parar sem tocar na Central de Notificações nem na rede.
    struct Dependencies {
        var notifyOffer: @MainActor (OfferAnalysis, Bool, UUID?) -> Void = { analysis, sound, uid in
            NotificationService.shared.notify(analysis, sound: sound, recordUID: uid)
        }
        var assessDestination: @MainActor (String) async -> RiskAssessment? = { destination in
            await RiskCheckService.shared.assess(destination: destination)
        }
        /// Destino sem número (Lalamove). Só aponta área mapeada, nunca diz que está livre.
        var assessStreet: @MainActor (String) async -> RiskAssessment? = { destination in
            await RiskCheckService.shared.assess(street: destination)
        }
        var assessRoute: @MainActor (_ pickup: String, _ destination: String) async -> RouteAssessment? = { pickup, destination in
            await RiskCheckService.shared.assessRoute(pickup: pickup, destination: destination)
        }
        var drive: @MainActor (_ origin: String, _ destination: String) async -> RiskCheckService.Drive? = { origin, destination in
            await RiskCheckService.shared.drive(from: origin, to: destination)
        }
        var notifyRisk: @MainActor (RiskAssessment, Bool) -> Void = { risk, sound in
            NotificationService.shared.notifyRisk(risk, sound: sound)
        }
        var notifyRoute: @MainActor (RouteAssessment, (name: String, bairro: String)?, Bool) -> Void = { route, zone, sound in
            NotificationService.shared.notifyRoute(route, excluding: zone, sound: sound)
        }
        /// Corrida aceita cujo destino só apareceu depois. O aviso diz isso, para não parecer da oferta que está na tela.
        var notifyAcceptedRisk: @MainActor (RiskAssessment, Bool) -> Void = { risk, sound in
            NotificationService.shared.notifyRisk(risk, sound: sound, accepted: true)
        }
        var notifyAcceptedRoute: @MainActor (RouteAssessment, (name: String, bairro: String)?, Bool) -> Void = { route, zone, sound in
            NotificationService.shared.notifyRoute(route, excluding: zone, sound: sound, accepted: true)
        }
        /// Aviso silencioso com os destinos guardados (atual, próxima). Os dois nil = tirar o aviso.
        var showPinned: @MainActor (_ current: String?, _ next: String?) -> Void = { current, next in
            NotificationService.shared.showPinned(current: current, next: next)
        }
        /// O daemon de notificações do simulador pode bloquear por minutos na primeira limpeza.
        /// Testes do controlador substituem esta chamada; o app mantém a limpeza real por padrão.
        var clearCaptureStopped: @MainActor () -> Void = {
            NotificationService.shared.clearCaptureStopped()
        }
        /// Seletor aberto: sai o aviso já dado, e as repetições esperam a captura ligar.
        var acknowledgeCaptureStopped: @MainActor () -> Void = {
            NotificationService.shared.acknowledgeCaptureStopped()
        }
        /// nil = agora. Leva junto as repetições (`CaptureNotice`).
        var notifyCaptureStopped: @MainActor (TimeInterval?) -> Void = { delay in
            NotificationService.shared.notifyCaptureStopped(after: delay)
        }
        /// Sobrou aviso agendado por um processo que o iOS encerrou.
        var hasUpcomingStoppedNotice: @MainActor () -> Bool = {
            NotificationService.shared.stoppedRings.hasUpcoming()
        }
        var requestAuthorization: @MainActor () async -> Void = {
            _ = await NotificationService.shared.requestAuthorization()
        }
        var notificationProblem: @MainActor () async -> NotificationProblem? = {
            await NotificationService.shared.currentProblem()
        }
        var isLowPower: @MainActor () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
        var isAppActive: @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
        /// Espera do religamento pedido pelo toque no aviso antes de abrir o seletor. Premissa, a medir.
        var resumePatience: TimeInterval = 5
    }

    private(set) var state: ScreenCaptureService.State = .idle
    /// Quando o sistema encerrou a captura (tela apagada, bloqueada ou o controle do iPhone). nil = ligada, ou parada no botão.
    private(set) var endedBySystemAt: Date?
    /// "Captura parou" ou as repetições podem estar agendadas no iOS.
    private var stoppedNoticesArmed = false
    /// Captura caída com aviso por tocar. Sem o botão, só religar ou fechar o turno calaria as repetições.
    var canSilenceStoppedNotices: Bool { stoppedNoticesArmed && !isRunning }
    private(set) var lastAnalysis: OfferAnalysis?
    private(set) var lastAnalysisDate: Date?
    /// Área de risco do destino da última oferta. nil = ainda checando, desligado ou sem destino.
    private(set) var lastRisk: RiskAssessment?
    /// Verdadeiro quando a checagem rodou e não conseguiu resposta.
    private(set) var lastRiskUnverified = false

    /// Fase 2: situação da checagem do trajeto busca -> destino da última oferta.
    enum RouteStatus: Equatable {
        case idle                       // desligado ou sem destino
        case checking
        case noPickup                   // oferta sem endereço de busca (ex.: 99 Entrega)
        case unverified                 // sem rede, Apple recusou ou endereço não achado
        case done(RouteAssessment)
    }
    private(set) var routeStatus: RouteStatus = .idle

    /// Volta vazia do destino até a casa do motorista.
    enum ReturnStatus: Equatable {
        case idle                       // oferta sem destino
        case noHome                     // endereço de casa não preenchido em Ajustes
        case checking
        case unverified
        case done(ReturnTrip)
    }
    private(set) var returnStatus: ReturnStatus = .idle
    @ObservationIgnored private var returnTask: Task<Void, Never>?
    private(set) var offersSeen = 0
    /// Última lista da Lalamove lida, com a hora. Só aparece no Monitor, sem aviso e sem histórico.
    private(set) var lalamoveCards: [LalamoveParser.Card] = []
    private(set) var lalamoveCardsAt: Date?
    /// Por que o aviso de oferta não chegaria agora. nil = nada errado, ou ainda não conferido.
    private(set) var notificationProblem: NotificationProblem?
    private(set) var lastOCRText = ""          // para depurar o parser na tela

    var isRunning: Bool { state == .running || state == .picking }

    private let capture: any CaptureControlling
    private let processor = FrameProcessor()
    private let dependencies: Dependencies
    private var modelContext: ModelContext?

    // Religamento depois do bloqueio de tela.
    /// A captura caiu e há uma tentativa pendente para o próximo desbloqueio.
    @ObservationIgnored private var waitingForUnlock = false
    /// Tentativas automáticas desde a última captura estável. Teto evita laço de liga e cai.
    @ObservationIgnored private var autoAttempts = 0
    @ObservationIgnored private var lastResumeAt: Date?
    /// Última queda, para só religar ao abrir o app enquanto o turno ainda é o mesmo (`ResumePolicy`).
    @ObservationIgnored private var lastDropAt: Date?
    @ObservationIgnored private var lastDropByUser = false
    /// O motorista tocou "Captura parou" com um religamento subindo: o seletor só abre se ele falhar.
    @ObservationIgnored private var pickerIfResumeFails = false
    /// Sobe a cada toque no aviso: prazo de um toque antigo não mexe no religamento de outro.
    @ObservationIgnored private var tapCount = 0
    /// A tentativa dos 3 s só vale perto da queda. Se o iOS suspendeu o app no meio da espera, ela acordaria
    /// horas depois, ao abrir o app, sem passar pela `ResumePolicy`.
    private static let immediateResumeWindow: TimeInterval = 10
    @ObservationIgnored private var unlockObserver: NSObjectProtocol?
    // Telemetria (pesquisa de 10/12/2026). Só observa, não muda o religamento.
    @ObservationIgnored private let metrics = MetricsStore.shared
    @ObservationIgnored private let watch: WatchStore
    /// `charge` = menor carga vista desde a última pausa (ver `CaptureMetrics.discharge`).
    @ObservationIgnored private var previousSample: (date: Date, charge: Double?)?
    @ObservationIgnored private var enabledBattery = false
    @ObservationIgnored private var readingEnabled = false
    @ObservationIgnored private var lockObserver: NSObjectProtocol?
    /// Episódio de queda aberto (regras em Core/DropTracker.swift). O "aberto" também fica em UserDefaults:
    /// queda aberta quando o app morre conta como queda sem volta no próximo início.
    @ObservationIgnored private var drops = DropTracker() {
        didSet { UserDefaults.standard.set(drops.isOpen, forKey: Self.openDropKey) }
    }
    private static let openDropKey = "telemetryOpenDrop"
    /// O aviso de bloqueio já chegou alguma vez: o iPhone tem senha e os avisos são confiáveis.
    private static let passcodeSeenKey = "telemetryPasscodeSeen"
    /// A subida em curso veio do religamento automático (true) ou do seletor (false).
    @ObservationIgnored private var startIsResume = false
    private static let maxAutoAttempts = 3
    /// Stream que cai menos de 2 min depois de religar conta como tentativa falha (evita laço liga e cai).
    private static let stableAfter: TimeInterval = 120
    /// Espera do aviso agendado na primeira queda. Cobre o desbloqueio rápido sem incomodar.
    private static let firstDropGrace: TimeInterval = 15

    // Vigia de silêncio. O stream pode morrer sem erro e o iOS pode encerrar o app: nos dois casos nenhum código
    // nosso roda. Por isso "Captura parou" fica sempre agendado no sistema, e cada lote de quadros o empurra.
    /// Espera do aviso, contada do último agendamento. Como ele é renovado a cada `silenceRenewal` e os quadros vêm em
    /// lotes de 10 s, o aviso sai com 110 a 150 s de silêncio. A maior pausa normal medida foi de 57 s (10 a 15/12/2026).
    static let silenceLimit: TimeInterval = 150
    /// Reagendar a cada lote seria trabalho à toa.
    private static let silenceRenewal: TimeInterval = 30
    /// Captura viva manda lote a cada 10 s, e trazer o app para a frente muda a tela. Mais que isto sem lote, depois
    /// do toque no aviso, é stream morto.
    private static let silenceDead: TimeInterval = 20
    /// Quadro que chega logo depois do toque prova que a captura está viva.
    private static let silenceRecheck: TimeInterval = 1.5
    @ObservationIgnored private var lastFramesAt: Date?
    @ObservationIgnored private var silenceArmedAt: Date?

    init(dependencies: Dependencies = Dependencies(), capture: any CaptureControlling = ScreenCaptureService(),
         watch: WatchStore = .shared) {
        self.dependencies = dependencies
        self.watch = watch
        self.capture = capture
        capture.onFrame = { [processor] buffer in processor.ingest(buffer) }
        capture.onStateChange = { [weak self] newState in self?.stateChanged(newState) }
        capture.onCaptureLost = { [weak self] afterResume, byUser in
            self?.captureLost(afterResume: afterResume, byUser: byUser)
        }
        capture.onCaptureError = { [metrics, isLowPower = dependencies.isLowPower] moment, domain, code in
            metrics.record(.captureError(moment: moment, label: CaptureFailure.label(domain: domain, code: code),
                                         background: UIApplication.shared.applicationState == .background,
                                         lowPower: isLowPower()))
        }
        NotificationService.shared.installDelegate()
        NotificationService.shared.onRestartTapped = { [weak self] in self?.restartFromNotification() }
        NotificationService.shared.onAcceptTapped = { [weak self] uid in self?.setAccepted(true, uid: uid) }
        stoppedNoticesArmed = dependencies.hasUpcomingStoppedNotice()
        ReadingCheck.shared.isReading = { [weak self] in self?.isReading() ?? false }
        // Com código no iPhone, este aviso chega logo depois do desbloqueio. Sem código, não chega:
        // nesse caso só a notificação "Captura parou" cobre.
        unlockObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.deviceUnlocked() }
        }
        // Só para a telemetria: com senha, chega alguns segundos depois do bloqueio.
        lockObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.deviceLocked() }
        }
        if UserDefaults.standard.bool(forKey: Self.openDropKey) {
            metrics.record(.dropAbandoned)          // app encerrado com a captura caída
            UserDefaults.standard.set(false, forKey: Self.openDropKey)
        }
        processor.onOffer = { [weak self] output in
            Task { @MainActor in self?.handle(output) }
        }
        processor.onScreen = { [weak self] screen in
            Task { @MainActor in self?.handleScreen(screen) }
        }
        NotificationService.shared.onQueueChanged = { [weak self] in self?.queueChanged() }
        processor.onDebugText = { [weak self] text in
            Task { @MainActor in self?.lastOCRText = text }
        }
        processor.onMetric = { [metrics] event in metrics.record(event) }
        processor.onOCRStuck = { NotificationService.shared.notifyOCRStuck() }
        capture.onFrameStats = { [weak self, metrics] s in
            metrics.record(.frames(complete: s.complete, idle: s.idle, other: s.other,
                                   longestGapAny: s.longestGapAny, longestGapComplete: s.longestGapComplete))
            let date = Date.now
            Task { @MainActor [weak self] in
                self?.framesArrived(at: date)
                self?.sampleCapture(at: date)
            }
        }
    }

    /// Intervalos entre lotes reais, sem contar interrupções, pausas ou tempo na tela do app.
    private func sampleCapture(at date: Date) {
        pruneQueue()        // a captura segue viva com o Uber na frente: é aqui que o prazo vence na hora
        guard state == .running, readingEnabled, Date.now.timeIntervalSince(date) < 2 else {
            previousSample = nil
            return
        }
        // Com o leitor travado nenhuma oferta é avisada: não é tempo vigiado.
        if OCRService.degradedSeconds() == nil { watch.seen(at: date) } else { watch.close(.readerStuck, at: date) }
        let device = UIDevice.current
        let level = Double(device.batteryLevel)
        let charge: Double? = device.batteryState == .unplugged && level >= 0 ? level : nil
        let step = CaptureMetrics.discharge(lowest: previousSample?.charge, charge: charge)
        defer { previousSample = (date, step.lowest) }
        guard let previousSample, Calendar.current.isDate(previousSample.date, inSameDayAs: date) else { return }
        let seconds = date.timeIntervalSince(previousSample.date)
        metrics.record(.monitoring(seconds: seconds, dischargePoints: step.points))
        metrics.record(.device(seconds: seconds, thermal: Self.thermalName(ProcessInfo.processInfo.thermalState),
                               lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
    }

    /// Nomes fixos: viram chave do contador.
    private static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "normal"
        case .fair: return "morno"
        case .serious: return "quente"
        case .critical: return "crítico"
        @unknown default: return "outro"
        }
    }

    private func armStoppedNotices(_ delay: TimeInterval?) {
        if !stoppedNoticesArmed { stoppedNoticesArmed = true }      // repetir o valor redesenharia o Monitor a cada lote
        dependencies.notifyCaptureStopped(delay)
    }

    private func clearStoppedNotices() {
        if stoppedNoticesArmed { stoppedNoticesArmed = false }
        dependencies.clearCaptureStopped()
    }

    /// Chegou um lote de quadros. O lote que fecha um stream chega com o estado já fora de `.running` e não conta,
    /// senão ele adiaria o aviso da própria queda.
    func framesArrived(at now: Date) {
        guard state == .running else { return }
        lastFramesAt = now
        let armedFor = silenceArmedAt.map { now.timeIntervalSince($0) }
        // Vale a idade do agendamento, e não a do último quadro: é ela que diz se o aviso já saiu.
        if let armedFor, armedFor >= Self.silenceLimit { clearStoppedNotices() }
        guard armedFor.map({ $0 >= Self.silenceRenewal }) ?? true else { return }
        silenceArmedAt = now
        armStoppedNotices(Self.silenceLimit)
    }

    /// Captura ligada e mandando quadro. O stream pode morrer sem erro, com o estado ainda em "ligada": passado o prazo do
    /// vigia, conta como desligada, que é quando "Captura parou" também sai.
    func isReading(at now: Date = .now) -> Bool {
        guard state == .running, let lastFramesAt else { return false }
        return now.timeIntervalSince(lastFramesAt) < Self.silenceLimit
    }

    /// Lê de novo se o aviso de oferta chegaria. Chamado ao abrir o app e ao iniciar a captura.
    func refreshNotificationProblem() {
        Task { @MainActor [weak self, check = dependencies.notificationProblem] in
            let problem = await check()
            self?.notificationProblem = problem
        }
    }

    /// Botão "Perdi uma oferta" do diagnóstico.
    func reportMissedOffer() {
        metrics.record(.missedByUser)
        metrics.flush()
    }

    func attach(_ context: ModelContext) {
        modelContext = context
        applyPendingAccepts()
        purgeOldAddresses()
        queueChanged()
    }

    /// Retenção do endereço do passageiro (Ajustes). Roda ao abrir o app e sempre que ele volta para a tela.
    func purgeOldAddresses() {
        pruneQueue()
        guard let modelContext else { return }
        let purged = OfferRecord.purgeAddresses(olderThan: SettingsStore.addressRetentionHours, in: modelContext)
        NotificationService.shared.removeDeliveredOffers(for: purged)
    }

    func toggle() {
        if isRunning { stop() } else { Task { await start() } }
    }

    func start() async {
        await dependencies.requestAuthorization()
        refreshNotificationProblem()
        resetRecovery()
        dependencies.acknowledgeCaptureStopped()
        processor.reset()
        forgetScreen()
        OCRService.warmUp()
        startIsResume = false
        capture.start()
    }

    func stop() {
        endSession()
        clearStoppedNotices()
    }

    private func endSession() {
        // OCR, geocodificação e rotas podem terminar depois deste ponto: nenhum trabalho da sessão
        // encerrada pode gravar, mudar o cartão ou avisar. A geração também invalida o vigia da rota.
        processor.reset()
        forgetScreen()
        riskTask?.cancel()
        riskTask = nil
        riskGeneration += 1
        acceptedRiskTasks.forEach { $0.cancel() }
        acceptedRiskTasks = []
        recentAlerts = [:]
        returnTask?.cancel()
        returnTask = nil
        // O cartão da última oferta continua na tela, então o alerta que já saiu continua com ele: apagar
        // faria destino em área de risco parecer destino sem alerta. Só o que estava no meio vira "não verificado".
        if riskPending { lastRiskUnverified = true; riskPending = false }
        if routeStatus == .checking { routeStatus = .unverified }
        if returnStatus == .checking { returnStatus = .unverified }
        resetRecovery()
        endedBySystemAt = nil
        if let event = drops.abandon() { metrics.record(event) }   // Parar explícito com a captura caída
        capture.stop()
        watch.close(.stopped)            // depois de uma queda já está fechado, com o motivo dela
        metrics.flush()
    }

    /// Sessão nova: leitura do painel da sessão anterior não confirma nada. A fila guardada continua.
    private func forgetScreen() {
        navigation = nil
        navigationAt = nil
        stageFilter = StageFilter()
        acceptedCard = nil
        lalamoveCards = []
        lalamoveCardsAt = nil
    }

    // MARK: Religamento

    private func stateChanged(_ newState: ScreenCaptureService.State) {
        state = newState
        previousSample = nil
        if newState == .running && !UIDevice.current.isBatteryMonitoringEnabled {
            UIDevice.current.isBatteryMonitoringEnabled = true
            enabledBattery = true
        } else if newState != .running && enabledBattery {
            UIDevice.current.isBatteryMonitoringEnabled = false
            enabledBattery = false
        }
        if newState == .running {
            waitingForUnlock = false
            pickerIfResumeFails = false
            endedBySystemAt = nil
            clearStoppedNotices()
            lastFramesAt = nil
            silenceArmedAt = nil
            framesArrived(at: .now)          // cobre também o stream que sobe e nunca manda quadro
            if let event = drops.back(at: .now, automatic: startIsResume,
                                      passcodeKnown: UserDefaults.standard.bool(forKey: Self.passcodeSeenKey)) {
                metrics.record(event)
            }
        }
        // Seletor cancelado depois de uma queda (.idle) mantém a queda aberta: o motorista pode tentar de novo.
    }

    private func resetRecovery() {
        waitingForUnlock = false
        autoAttempts = 0
        lastResumeAt = nil
        lastDropAt = nil
        lastDropByUser = false
        pickerIfResumeFails = false
    }

    /// A captura caiu sem stop(). Tenta religar no desbloqueio. Se já está desbloqueado, tenta em 3 s.
    /// Falhou, ou caiu de novo logo depois de religar: avisa por notificação e ainda espera o próximo desbloqueio.
    private func captureLost(afterResume: Bool, byUser: Bool) {
        if !afterResume {
            watch.close(byUser ? .droppedByUser : .dropped)
            lastDropAt = .now
            lastDropByUser = byUser
            pickerIfResumeFails = false
            if byUser {
                let away = !dependencies.isAppActive()
                endSession()
                endedBySystemAt = .now       // depois do `endSession()`, que limpa: o Monitor precisa dizer que caiu
                // Não religa sozinho, só não deixa o motorista rodar achando que a leitura continua: em 15/12 este
                // erro veio com o Uber na frente, sem aviso. Não limpa antes de avisar: o mesmo identificador já
                // substitui, e o iOS apaga em outra thread, o que poderia levar as repetições recém-agendadas.
                if away { armStoppedNotices(nil) } else { clearStoppedNotices() }
                return
            }
            metrics.record(.streamDrop)
            drops.drop(at: .now, unlocked: UIApplication.shared.isProtectedDataAvailable)
        }
        if afterResume, pickerIfResumeFails {
            pickerIfResumeFails = false
            // Se o motorista já voltou ao Uber, o seletor não apareceria: segue o aviso normal.
            if dependencies.isAppActive() {
                Task { await start() }
                return
            }
        }
        let droppedRightAfterResume = lastResumeAt.map { Date.now.timeIntervalSince($0) < Self.stableAfter } ?? false
        if !afterResume && !droppedRightAfterResume { autoAttempts = 0 }   // vinha estável: zera o teto
        if afterResume || droppedRightAfterResume || autoAttempts >= Self.maxAutoAttempts {
            armStoppedNotices(nil)
        } else {
            // Primeira queda: o aviso fica agendado no sistema e sai sozinho em alguns segundos,
            // mesmo que o app seja suspenso antes de tentar religar. Religar com sucesso cancela.
            armStoppedNotices(Self.firstDropGrace)
        }
        guard autoAttempts < Self.maxAutoAttempts else {
            waitingForUnlock = false
            return
        }
        waitingForUnlock = true
        // Tentativa imediata só na primeira queda. Depois de uma falha, só o desbloqueio tenta de novo,
        // senão as tentativas se gastam com a tela ainda bloqueada e o desbloqueio fica sem nenhuma.
        if !afterResume && !droppedRightAfterResume && UIApplication.shared.isProtectedDataAvailable {
            // Pode ser o começo do bloqueio (os dados só ficam indisponíveis alguns segundos depois).
            // A espera curta dá tempo para isso. Se a tentativa falhar, o desbloqueio tenta outra vez.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.waitingForUnlock, UIApplication.shared.isProtectedDataAvailable,
                      let droppedAt = self.lastDropAt,
                      Date.now.timeIntervalSince(droppedAt) < Self.immediateResumeWindow else { return }
                self.tryResume()
            }
        }
    }

    /// Telemetria: a tela bloqueada não é tempo cego. Zera o início até o desbloqueio.
    private func deviceLocked() {
        UserDefaults.standard.set(true, forKey: Self.passcodeSeenKey)
        drops.locked()
    }

    private func deviceUnlocked() {
        drops.unlocked(at: .now)      // sempre recomeça: a queda pode ter sido o próprio bloqueio
        guard waitingForUnlock, ResumePolicy.allowsOnOpen(droppedAt: lastDropAt, byUser: lastDropByUser, now: .now) else { return }
        tryResume()
    }

    private func tryResume() {
        guard capture.canResume, autoAttempts < Self.maxAutoAttempts else {
            waitingForUnlock = false
            armStoppedNotices(nil)
            return
        }
        waitingForUnlock = false
        autoAttempts += 1
        lastResumeAt = .now
        metrics.record(.resumeAttempt)
        startIsResume = true
        if !capture.resume() {
            startIsResume = false
            armStoppedNotices(nil)
        }
    }

    /// O app veio para a frente com a captura caída. Sem código no iPhone este é o único gatilho certo.
    func openedByDriver(now: Date = .now) {
        guard waitingForUnlock, capture.canResume,
              ResumePolicy.allowsOnOpen(droppedAt: lastDropAt, byUser: lastDropByUser, now: now) else { return }
        tryResume()
    }

    /// Toque em "Captura parou": o app já está na frente, então o seletor do sistema funciona.
    /// O mesmo toque deixa o app ativo, e aí `openedByDriver` já pode ter um religamento subindo (ou vai ter,
    /// a ordem dos dois não é garantida). Abrir o seletor por cima mataria a tentativa sem registrar o resultado.
    func restartFromNotification() {
        guard !isRunning else {
            restartIfSilent()
            return
        }
        openedByDriver()
        guard capture.isResuming else { Task { await start() }; return }
        pickerIfResumeFails = true
        tapCount += 1
        let tap = tapCount
        // `startCapture` não tem prazo próprio: sem isto, um que nunca volta deixaria o toque sem efeito.
        let tappedAt = Date.now
        Task { @MainActor [weak self, patience = dependencies.resumePatience] in
            try? await Task.sleep(for: .seconds(patience))
            guard let self, self.tapCount == tap, self.pickerIfResumeFails, !self.isRunning else { return }
            self.pickerIfResumeFails = false
            // App suspenso durante a espera: acordar muito depois não é mais resposta ao toque.
            guard Date.now.timeIntervalSince(tappedAt) < patience + 10 else { return }
            if self.dependencies.isAppActive() { await self.start() } else { self.armStoppedNotices(nil) }
        }
    }

    /// O aviso saiu pelo vigia de silêncio: o estado ainda diz "ligada", mas o stream não manda nada.
    private func restartIfSilent() {
        guard state == .running else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.silenceRecheck))
            guard let self, self.state == .running, let last = self.lastFramesAt,
                  Date.now.timeIntervalSince(last) >= Self.silenceDead else { return }
            // Toque na tela bloqueada: o app pode ainda não estar na frente, e sem ele o seletor não abre. O toque já
            // consumiu o aviso e, com o stream morto, ninguém o agendaria de novo.
            if self.dependencies.isAppActive() { await self.start() } else { self.armStoppedNotices(nil) }
        }
    }

    /// `visible` = o app pode estar na tela (scenePhase diferente de .background). Nesse caso o OCR pausa,
    /// porque a tela do app tem R$ e km. A captura continua viva e a leitura volta quando o Uber vem para a frente.
    func appBecameActive(_ visible: Bool) {
        readingEnabled = !visible
        previousSample = nil
        processor.setPaused(visible)
        if visible {
            watch.close(.onScreen)
            purgeOldAddresses()
        } else {
            metrics.flush()
            watch.flush()
        }
    }

    /// Entrada única para uma oferta lida, venha da captura ou do teste manual.
    /// `simulated` = teste manual: mostra o cartão e notifica, mas não grava no histórico real.
    func handle(_ output: FrameProcessor.Output, simulated: Bool = false) {
        guard processor.isCurrentSession(output.epoch) else { return }      // Parar entrou antes deste aviso
        if output.isReoffer, alertAgain(output.offer) { return }
        let settings = SettingsStore.current()
        var analysis = OfferCalculator.analyze(output.offer, settings: settings)
        // A conta da encadeada parte do painel do Uber. Não vale para pedido da Lalamove.
        if !simulated, !output.offer.isLalamove { analysis.chained = chainedRide(with: analysis) }
        lastAnalysis = analysis
        lastAnalysisDate = .now
        if !simulated { offersSeen += 1 }

        // Grava antes de notificar: o botão "Aceitei" da notificação precisa do uid do registro.
        var record: OfferRecord?
        if !simulated, let modelContext {
            let r = OfferRecord(analysis: analysis, costPerKm: settings.costPerKm, rawText: output.rawText)
            modelContext.insert(r)
            modelContext.saveReporting("oferta")
            record = r
        }
        lastRecordUID = record?.uid
        lastAccepted = false
        dependencies.notifyOffer(analysis, SettingsStore.soundEnabled, record?.uid)
        checkRisk(of: output.offer, recordUID: record?.uid)
        checkReturn(of: analysis, settings: settings)
        // Por último: o cartão de aceite pode completar o destino desta oferta e refazer a checagem de risco.
        // Pedido da Lalamove fica fora: "Encontro com" e o cartão de aceite são do Uber e não podem casar com ele.
        if let uid = record?.uid, !output.offer.isLalamove { remember(output.offer, id: uid, at: record?.date ?? .now) }
    }

    /// A oferta já registrada voltou com o botão "Aceitar". Repete o aviso no mesmo registro: outro contaria a oferta duas
    /// vezes. O identificador também é o mesmo, então o aviso novo toma o lugar do antigo na Central.
    /// false = não há registro dela, e quem chamou segue como oferta nova.
    private func alertAgain(_ offer: ParsedOffer) -> Bool {
        // Pela assinatura, que ignora busca e viagem trocadas pelo OCR. Outro embarque ou outro destino é outra corrida.
        // No quadro com as pernas trocadas, a rua do embarque sai no lugar do destino (caso real de 07/12).
        guard let known = recentReads.last(where: { read in
            guard read.offer.signature == offer.signature, !Self.otherPickup(read.offer, offer) else { return false }
            if ParsedOffer.similarStreet(read.offer.destinationAddress, offer.destinationAddress) { return true }
            guard !read.offer.sameNumbers(as: offer),
                  let pickup = read.offer.pickupAddress, let destination = offer.destinationAddress else { return false }
            return ParsedOffer.similarStreet(pickup, destination)
        }) else { return false }
        // Leitura com outras pernas não completa o registro: o endereço dela pode ser o do embarque.
        let trusted = known.offer.sameNumbers(as: offer)
        // Outra oferta passou pelo cartão no meio: ele volta a mostrar esta.
        let returned = lastRecordUID != known.id
        if returned {
            lastRecordUID = known.id
            lastAccepted = modelContext.flatMap { OfferRecord.record(uid: known.id, in: $0) }?.accepted ?? false
        }
        // O destino que faltava completa o registro e já passa pela área de risco e pela volta.
        let late = trusted && known.offer.destinationAddress == nil && offer.destinationAddress != nil
        let read = trusted ? completed(known, with: offer, accepted: false) : known
        let settings = SettingsStore.current()
        // Os números da primeira leitura, para o aviso não contradizer o anterior nem o histórico. O tempo que ela não leu
        // entra só no aviso e no cartão: sem ele a meta por hora não conta, e um VALE poderia se repetir errado. O R$/km da
        // Uber também, senão o NÃO VALE do mínimo por km se repetiria com 1,50 na tela.
        var shown = read.offer
        if shown.sameNumbers(as: offer) {
            shown.pickupMin = shown.pickupMin ?? offer.pickupMin
            shown.tripMin = shown.tripMin ?? offer.tripMin
            shown.platformPerKm = shown.platformPerKm ?? offer.platformPerKm
        }
        var analysis = OfferCalculator.analyze(shown, settings: settings)
        analysis.chained = chainedRide(with: analysis)
        lastAnalysis = analysis
        lastAnalysisDate = .now
        dependencies.notifyOffer(analysis, SettingsStore.soundEnabled, read.id)
        if returned, !late { checkRisk(of: read.offer, recordUID: read.id) }
        // Com os minutos ou o R$/km que agora foram lidos, a volta também muda, mesmo que o destino tenha chegado junto:
        // a conta feita para o destino tardio ainda não os tinha.
        if (returned && !late) || shown != read.offer { checkReturn(of: analysis, settings: settings) }
        return true
    }

    /// Única limpeza por prazo. Corrida que vence leva junto o endereço que estava na Central.
    private func pruneQueue(now: Date = .now) {
        let changed = DestinationQueue.update { queue in
            let before = queue.slots
            queue.prune(lifetime: Self.queueLifetime, now: now)
            return queue.slots != before
        }
        if changed { queueChanged() }
    }

    private func remember(_ offer: ParsedOffer, id: UUID, at now: Date) {
        let read = ReadOffer(id: id, at: now, offer: offer)
        // Só mede: se for frequente, a mesma oferta com tarifa nova está saindo como duas.
        if let destination = offer.destinationAddress, recentReads.contains(where: {
            now.timeIntervalSince($0.at) < 60 && $0.offer.destinationAddress != nil
                && ParsedOffer.sameStreet($0.offer.destinationAddress, destination) && !$0.offer.sameNumbers(as: offer)
        }) { metrics.record(.ride("mesmo destino com outros números em até um minuto")) }
        recentReads = Array((recentReads.filter { now.timeIntervalSince($0.at) < 900 } + [read]).suffix(30))
        if let card = acceptedCard, now.timeIntervalSince(card.at) <= 60, card.offer.isSameRide(as: offer),
           !Self.otherPickup(card.offer, offer) {
            acceptedCard = nil
            applyAccept(completed(read, with: card.offer), at: card.at)
        }
    }

    /// Distância do destino até casa, para mostrar a oferta com a volta vazia. Não depende do alerta de risco.
    /// Só no cartão, sem aviso: um segundo banner, segundos depois, podia tomar o lugar do VALE (pedido de 22/12).
    private func checkReturn(of analysis: OfferAnalysis, settings: CostSettings) {
        returnTask?.cancel()
        let home = SettingsStore.homeAddress
        guard let destination = analysis.offer.destinationAddress else { returnStatus = .idle; return }
        guard !home.isEmpty else { returnStatus = .noHome; return }
        returnStatus = .checking
        let dependencies = self.dependencies
        returnTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let drive = await dependencies.drive(destination, home)
            guard let self, !Task.isCancelled else { return }
            guard let drive else { self.returnStatus = .unverified; return }
            let trip = ReturnTrip.evaluate(analysis, returnKm: drive.km, returnMinutes: drive.minutes, settings: settings)
            self.returnStatus = .done(trip)
        }
    }

    // MARK: Corrida em andamento

    /// Última leitura do painel do Uber. Fica na tela com o horário, porque a leitura pausa com este app aberto.
    private(set) var navigation: NavigationReading?
    private(set) var navigationAt: Date?
    @ObservationIgnored private var stageFilter = StageFilter()
    private struct ReadOffer { let id: UUID; let at: Date; let offer: ParsedOffer }
    /// Ofertas lidas há pouco, para ligar um sinal da tela à oferta certa.
    @ObservationIgnored private var recentReads: [ReadOffer] = []
    /// O cartão de aceite chega à main antes da oferta que veio no mesmo quadro.
    @ObservationIgnored private var acceptedCard: (offer: ParsedOffer, at: Date)?
    /// Cada aceite lido age uma vez. O cartão fica na tela e o motorista pode ter desfeito. Vale a corrida, e não o
    /// registro: o mesmo cartão relido depois da deduplicação ganha registro novo.
    @ObservationIgnored private var handledAccepts: [(offer: ParsedOffer, at: Date)] = []
    /// Ofertas já sugeridas com o cartão ainda na tela. Sem isto, "Não aceitei" voltaria a perguntar no quadro seguinte.
    @ObservationIgnored private var askedAccepts: [(offer: ParsedOffer, at: Date)] = []
    private static let acceptWindow: TimeInterval = 600
    /// Sem ver o cartão por este tempo, um aceite igual é outro aceite.
    private static let sameCardWindow: TimeInterval = 120
    /// Idade máxima do painel para a conta da corrida encadeada.
    private static let chainedFreshness: TimeInterval = 120

    private static var queueLifetime: TimeInterval {
        DestinationQueue.lifetime(hours: SettingsStore.addressRetentionHours)
    }

    var phase: RidePhase {
        .resolve(queue: DestinationQueue.load(), reading: navigation, readingAt: navigationAt, lastOfferAt: lastAnalysisDate)
    }

    func handleScreen(_ screen: FrameProcessor.Screen) {
        guard processor.isCurrentSession(screen.epoch) else { return }
        for phrase in screen.phrases { metrics.record(.screenPhrase(phrase)) }
        if let reading = screen.navigation {
            navigation = reading
            navigationAt = screen.at
        }
        if !screen.lalamoveCards.isEmpty {
            lalamoveCards = screen.lalamoveCards
            lalamoveCardsAt = screen.at
        }
        guard SettingsStore.followRide else { return }
        // Corrida esquecida de horas atrás não pode ocupar espaço nem receber evidência de outra.
        pruneQueue(now: screen.at)
        if let reading = screen.navigation, stageFilter.confirm(reading.stage, at: screen.at) {
            observe(reading, at: screen.at)
        }
        if let offer = screen.acceptedOffer {
            matchAccept(offer, at: screen.at)
        }
    }

    /// Qual oferta lida é a do cartão de aceite. Só guarda sozinho quando sobra uma. Na dúvida, pede confirmação.
    private func matchAccept(_ card: ParsedOffer, at now: Date) {
        let similar = recentReads.filter { $0.offer.sameNumbers(as: card) && now.timeIntervalSince($0.at) <= Self.acceptWindow }
        guard let latest = similar.last else { acceptedCard = (card, now); return }
        // Registro com endereço vem antes do que foi lido sem ele.
        let named = similar.filter { $0.offer.destinationAddress != nil }
        if card.destinationAddress != nil, let exact = named.last(where: { $0.offer.isSameRide(as: card) }) {
            return applyAccept(exact, at: now)
        }
        guard let read = named.last else {
            // Só há oferta sem destino, e de outro embarque: o cartão é de uma corrida que ainda não foi entregue.
            guard !Self.otherPickup(card, latest.offer) else { acceptedCard = (card, now); return }
            return applyAccept(completed(latest, with: card), at: now)
        }
        let single = named.allSatisfy { a in named.allSatisfy { $0.offer.isReread(of: a.offer) } }
        guard single else {
            metrics.record(.ride("aceite lido na tela, ofertas parecidas"))
            return suggestAmong(named, latest: read, card: card, at: now)
        }
        if read.offer.isReread(of: card) { applyAccept(read, at: now) } else { suggestAccept(read, at: now) }
    }

    /// Duas ofertas com os mesmos números. Sugere a que parece com o cartão. Sem nenhuma parecida, a mais recente,
    /// e só se este aceite ainda não foi guardado nem perguntado: uma leitura ruim não troca uma sugestão boa.
    private func suggestAmong(_ named: [ReadOffer], latest: ReadOffer, card: ParsedOffer, at now: Date) {
        func recent(_ list: [(offer: ParsedOffer, at: Date)], _ same: (ParsedOffer) -> Bool) -> Bool {
            list.contains { now.timeIntervalSince($0.at) <= Self.sameCardWindow && same($0.offer) }
        }
        if card.destinationAddress != nil, let close = named.last(where: { $0.offer.isReread(of: card) }) {
            guard !recent(handledAccepts, { close.offer.isReread(of: $0) }) else { return }
            return suggestAccept(close, at: now)
        }
        guard !recent(handledAccepts, { card.sameNumbers(as: $0) }),
              !recent(askedAccepts, { card.sameNumbers(as: $0) }) else { return }
        suggestAccept(latest, at: now)
    }

    /// Os dois embarques foram lidos e não são a mesma rua.
    private static func otherPickup(_ a: ParsedOffer, _ b: ParsedOffer) -> Bool {
        guard let x = a.pickupAddress, let y = b.pickupAddress else { return false }
        return !ParsedOffer.similarStreet(x, y)
    }

    /// A oferta foi lida sem o destino e o cartão de aceite dela trouxe: o registro passa a ter o endereço.
    private func completed(_ read: ReadOffer, with card: ParsedOffer, accepted: Bool = true) -> ReadOffer {
        guard read.offer.destinationAddress == nil, card.destinationAddress != nil else { return read }
        var offer = read.offer
        offer.destinationAddress = card.destinationAddress
        offer.pickupAddress = offer.pickupAddress ?? card.pickupAddress
        let full = ReadOffer(id: read.id, at: read.at, offer: offer)
        recentReads = recentReads.map { $0.id == read.id ? full : $0 }
        fillAddress(of: read.id, from: offer, accepted: accepted)
        return full
    }

    /// Só preenche o que estava vazio. Endereço já lido ou corrigido não muda.
    private func fillAddress(of id: UUID, from offer: ParsedOffer, accepted: Bool = true) {
        guard let modelContext, let destination = offer.destinationAddress,
              let record = OfferRecord.record(uid: id, in: modelContext), record.destinationAddress == nil else { return }
        record.destinationAddress = destination
        record.pickupAddress = record.pickupAddress ?? offer.pickupAddress
        record.fillBairros()
        modelContext.saveReporting("endereço tardio")
        let slots = DestinationQueue.load().slots
        if slots.current == id || slots.next == id { queueChanged() }
        checkLateDestination(of: id, offer: offer, accepted: accepted)
    }

    /// Os números são iguais e a guardada não tem destino. Decide o embarque. Sem ele, só vale se ela nem começou.
    private func isSamePickup(_ kept: (id: UUID, offer: ParsedOffer), _ read: ReadOffer) -> Bool {
        if let a = kept.offer.pickupAddress, let b = read.offer.pickupAddress { return ParsedOffer.similarStreet(a, b) }
        let detail = DestinationQueue.load().detail(kept.id)
        return detail?.pickupSeenAt == nil && detail?.tripStartedAt == nil
    }

    private func suggestAccept(_ read: ReadOffer, at now: Date) {
        askedAccepts.removeAll { now.timeIntervalSince($0.at) > Self.sameCardWindow }
        if let index = askedAccepts.firstIndex(where: { read.offer.isReread(of: $0.offer) }) {
            askedAccepts[index].at = now
            return
        }
        askedAccepts.append((read.offer, now))
        let new = DestinationQueue.update { queue in
            let before = queue.suggestion?.id
            queue.suggest(read.id, seenOnScreen: true, at: now)
            return queue.suggestion?.id != before
        }
        if new { metrics.record(.ride("aceite lido na tela, pede confirmação")) }
    }

    /// Corrida da fila com os mesmos números, lida perto desta. Cobre o reinício do app com o cartão ainda na tela.
    private func queued(like read: ReadOffer) -> (id: UUID, offer: ParsedOffer)? {
        guard let modelContext else { return nil }
        for id in DestinationQueue.load().slots.all {
            guard let record = OfferRecord.record(uid: id, in: modelContext),
                  abs(record.date.timeIntervalSince(read.at)) <= Self.acceptWindow else { continue }
            var offer = ParsedOffer(fare: record.fare, pickupKm: record.pickupKm, tripKm: record.tripKm)
            offer.destinationAddress = record.destinationAddress
            offer.pickupAddress = record.pickupAddress
            if offer.sameNumbers(as: read.offer) { return (id, offer) }
        }
        return nil
    }

    private func applyAccept(_ read: ReadOffer, at now: Date) {
        handledAccepts.removeAll { now.timeIntervalSince($0.at) > Self.sameCardWindow }
        // Guardada sem destino e relida com ele: completa a que já está na fila, se não pode ser outra corrida.
        if read.offer.destinationAddress != nil, let kept = queued(like: read), kept.offer.destinationAddress == nil {
            guard isSamePickup(kept, read) else { return suggestAccept(read, at: now) }
            fillAddress(of: kept.id, from: read.offer)
        }
        if let index = handledAccepts.firstIndex(where: { read.offer.isReread(of: $0.offer) }) {
            handledAccepts[index].at = now
            if handledAccepts[index].offer.destinationAddress == nil { handledAccepts[index].offer = read.offer }
            return
        }
        // Mesmos números e outra rua: ou é o mesmo cartão muito mal lido, ou é outra corrida. O motorista decide.
        let twin = handledAccepts.contains { read.offer.sameNumbers(as: $0.offer) }
        handledAccepts.append((read.offer, now))
        if twin { return suggestAccept(read, at: now) }
        if let kept = queued(like: read) {
            let slots = DestinationQueue.load().slots
            if slots.current == kept.id || slots.next == kept.id, kept.offer.isReread(of: read.offer) {
                // Já guardada por outro registro da mesma oferta: só anota a hora, sem ocupar outro espaço.
                DestinationQueue.update { $0.acceptedOnScreen(kept.id, readAt: read.at, at: now) }
                metrics.record(.ride("aceite lido na tela, sem mudar a fila"))
            } else {
                suggestAccept(read, at: now)       // reoferecida depois de encerrada, ou parecida com uma guardada
            }
            return
        }
        // A dúvida que havia sobre esta mesma corrida acabou.
        if let doubt = DestinationQueue.load().suggestion, doubt.id != read.id,
           recentReads.contains(where: { $0.id == doubt.id && $0.offer.sameNumbers(as: read.offer) }) {
            DestinationQueue.update { $0.dismissSuggestion() }
        }
        let kept = DestinationQueue.update { $0.acceptedOnScreen(read.id, readAt: read.at, at: now) }
        metrics.record(.ride(kept ? "aceite lido na tela, guardada" : "aceite lido na tela, sem mudar a fila"))
        queueChanged()
    }

    private func observe(_ reading: NavigationReading, at now: Date) {
        let before = DestinationQueue.load()
        let change = DestinationQueue.update { $0.observe(reading.stage, minutes: reading.minutes, at: now) }
        let entered = before.stage != reading.stage
        if entered { metrics.record(.ride(reading.stage == .toPickup ? "encontro com" : "destino de")) }
        switch change {
        case .none:
            guard entered, reading.stage == .toPickup, before.current == nil else { return }
            // A mesma oferta relida conta uma vez só, senão ela mesma viraria "duas parecidas".
            var distinct: [ReadOffer] = []
            for read in recentReads.reversed() where !read.offer.pickupUnknown
                && !distinct.contains(where: { $0.offer.isSameRide(as: read.offer) }) { distinct.append(read) }
            let candidates = distinct.map {
                DestinationQueue.Candidate(id: $0.id, readAt: $0.at, pickupKm: $0.offer.pickupKm)
            }
            guard let id = DestinationQueue.likelyAccepted(candidates, remainingKm: reading.km, now: now) else { return }
            DestinationQueue.update { $0.suggest(id, at: now) }
            metrics.record(.ride("possível aceite sugerido"))
        case .tripStarted:
            metrics.record(.ride("viagem da atual começou"))
        case .advanced(let from, _):
            metrics.record(.ride("próxima virou atual"))
            measure(from, before: before)
            queueChanged()
        case .ended(let id):
            metrics.record(.ride("atual encerrada sem próxima"))
            measure(id, before: before)
            queueChanged()
        }
    }

    /// Fim = última vez que "Destino de" apareceu. O painel da corrida seguinte pode demorar a entrar.
    private func measure(_ id: UUID?, before: DestinationQueue) {
        guard let id, let detail = before.detail(id), before.stage == .toDestination, let modelContext,
              let record = OfferRecord.record(uid: id, in: modelContext) else { return }
        guard let sample = RideTiming.measure(detail: detail, endedAt: before.stageAt, remainingAtEnd: before.stageMinutes,
                                              offeredPickup: record.pickupMin, offeredTrip: record.tripMin,
                                              origin: RideTiming.bairro(in: record.pickupAddress),
                                              destination: RideTiming.bairro(in: record.destinationAddress)) else { return }
        RideTiming.append(sample)
        metrics.record(.ride("tempo medido"))
    }

    /// A fila mudou, por toque, aviso ou tela: o aviso com os endereços guardados acompanha.
    func queueChanged() {
        guard let modelContext else { return }       // app aberto só para tratar a ação: `attach` refaz
        let queue = DestinationQueue.load()
        func address(_ id: UUID?) -> String? {
            guard let id, let record = OfferRecord.record(uid: id, in: modelContext) else { return nil }
            return queue.detail(id)?.correctedDestination ?? record.destinationAddress
        }
        dependencies.showPinned(SettingsStore.pinnedNotice ? address(queue.current) : nil,
                                SettingsStore.pinnedNotice ? address(queue.next) : nil)
    }

    /// Só com o painel mostrando viagem em andamento há pouco. Sem isso, a oferta não é encadeada.
    private func chainedRide(with analysis: OfferAnalysis, now: Date = .now) -> ChainedRide? {
        guard let navigation, navigation.stage == .toDestination, let navigationAt,
              (0..<Self.chainedFreshness).contains(now.timeIntervalSince(navigationAt)) else { return nil }
        let queue = DestinationQueue.load()
        let anotherWaiting = queue.next != nil || queue.detail(queue.current)?.waitsForPickup == true || queue.needsCheck
        var current: ChainedRide.Current?
        if let id = queue.current, let modelContext,
           let record = OfferRecord.record(uid: id, in: modelContext) {
            var minutes: Double?
            if let pickup = record.pickupMin, let trip = record.tripMin { minutes = pickup + trip }
            current = .init(profit: record.profit, minutes: minutes)
        }
        return ChainedRide.evaluate(next: analysis, current: current, remainingMinutes: navigation.minutes,
                                    anotherWaiting: anotherWaiting)
    }

    // MARK: Corrida aceita
    /// Registro da última oferta. nil em oferta simulada (teste manual não entra no histórico).
    private(set) var lastRecordUID: UUID?
    private(set) var lastAccepted = false

    /// Botão "Aceitei" do cartão. Alterna.
    func toggleLastAccepted() {
        guard let uid = lastRecordUID else { return }
        setAccepted(!lastAccepted, uid: uid)
    }

    /// Vale para o cartão e para o botão da notificação. Sem contexto ainda (app aberto em segundo plano
    /// só para tratar a ação), guarda o uid e aplica em `attach`.
    func setAccepted(_ value: Bool, uid: UUID) {
        if let modelContext, OfferRecord.setAccepted(value, uid: uid, in: modelContext) {
            if uid == lastRecordUID { lastAccepted = value }
        } else if value {
            PendingAccepts.add(uid)
        }
    }

    private func applyPendingAccepts() {
        guard let modelContext else { return }
        for uid in PendingAccepts.drain() {
            OfferRecord.setAccepted(true, uid: uid, in: modelContext)
            if uid == lastRecordUID { lastAccepted = true }
        }
    }

    /// Destino -> área de risco, em paralelo à notificação da oferta (a geocodificação leva rede).
    /// Avisa de novo só se o destino estiver dentro ou perto, mesmo para oferta vermelha: segurança
    /// não depende de a corrida compensar.
    /// `recordUID` = registro do histórico desta oferta, onde o resultado fica guardado (nil em oferta simulada).
    private func checkRisk(of offer: ParsedOffer, recordUID: UUID?, accepted: Bool = false, onCard: Bool = true) {
        // Cada oferta abre uma geração nova e cancela a checagem anterior. Resultado de geração velha não muda o
        // cartão, o que também impede aviso em dobro se a mesma oferta for relida pelo OCR.
        if onCard {
            riskPending = false
            lastRisk = nil
            lastRiskUnverified = false
            routeStatus = .idle
            riskTask?.cancel()
            riskGeneration += 1
        }
        let generation = onCard ? riskGeneration : nil
        guard SettingsStore.riskAlertEnabled, let destination = offer.destinationAddress else { return }
        let pickup = offer.pickupAddress
        let ride = offer.signature
        let wantsRoute = SettingsStore.routeCheckEnabled
        if wantsRoute, onCard { routeStatus = pickup == nil ? .noPickup : .checking }
        if wantsRoute, pickup == nil { saveToHistory(recordUID) { $0.setRoute(.noPickup) } }

        // Vigia: nem a geocodificação nem o MKDirections têm timeout próprio. Passou do prazo, o cartão
        // deixa de dizer "conferindo". Se a resposta chegar depois, ela ainda atualiza o cartão.
        if wantsRoute, pickup != nil, onCard {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.routeCheckDeadline))
                guard let self, self.riskGeneration == generation, self.routeStatus == .checking else { return }
                self.routeStatus = .unverified
            }
        }

        let dependencies = self.dependencies
        if onCard { riskPending = true }
        let task = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let streetOnly = offer.isLalamove && !LalamoveParser.hasDoor(destination)
            let risk = await (streetOnly ? dependencies.assessStreet : dependencies.assessDestination)(destination)
            guard let self, !Task.isCancelled else { return }
            // O resultado pertence a ESTA oferta: grava no histórico mesmo que outra já tenha chegado.
            self.saveToHistory(recordUID) { $0.setRisk(risk) }
            if self.riskGeneration == generation {
                self.riskPending = false
                self.lastRisk = risk
                self.lastRiskUnverified = risk == nil
            } else if !accepted { return }
            if let risk, Self.zone(of: risk) == nil || self.isNewAlert("destino|\(ride)|\(destination)") {
                (accepted ? dependencies.notifyAcceptedRisk : dependencies.notifyRisk)(risk, SettingsStore.soundEnabled)
            }

            // Fase 2: o trajeto busca -> destino. O aviso do destino já saiu, a rota leva mais alguns segundos.
            guard wantsRoute, let pickup else { return }
            let route = await dependencies.assessRoute(pickup, destination)
            guard !Task.isCancelled else { return }
            let status: RouteStatus = route.map { RouteStatus.done($0) } ?? .unverified
            self.saveToHistory(recordUID) { $0.setRoute(status) }
            if self.riskGeneration == generation { self.routeStatus = status } else if !accepted { return }
            // O destino já foi avisado: a rota só avisa de outras áreas, para não repetir a mesma.
            guard let route, !route.primary.entersAny || self.isNewAlert("rota|\(ride)|\(pickup)|\(destination)") else { return }
            (accepted ? dependencies.notifyAcceptedRoute : dependencies.notifyRoute)(route, Self.zone(of: risk),
                                                                                     SettingsStore.soundEnabled)
        }
        // A corrida aceita não perde a checagem porque chegou outra oferta. Só Parar cancela.
        if accepted { acceptedRiskTasks.append(task) } else { riskTask = task }
    }

    private static func zone(of risk: RiskAssessment?) -> (name: String, bairro: String)? {
        guard case .inside(let name, let bairro)? = risk?.level else { return nil }
        return (name, bairro)
    }

    /// A mesma corrida, checada pela oferta e pelo aceite dela, avisa uma vez por minuto. Só vale com os mesmos números
    /// e o mesmo texto de endereço: repetir um aviso é melhor que calar o de outra oferta.
    private func isNewAlert(_ key: String, now: Date = .now) -> Bool {
        recentAlerts = recentAlerts.filter { now.timeIntervalSince($0.value) < 60 }
        guard recentAlerts[key] == nil else { return false }
        recentAlerts[key] = now
        return true
    }

    /// O destino só apareceu depois da oferta: ela tinha passado sem checagem de risco e sem a volta para casa.
    private func checkLateDestination(of id: UUID, offer: ParsedOffer, accepted: Bool) {
        let onCard = id == lastRecordUID
        if onCard {
            let settings = SettingsStore.current()
            var analysis = OfferCalculator.analyze(offer, settings: settings)
            analysis.chained = lastAnalysis?.chained
            lastAnalysis = analysis
            checkReturn(of: analysis, settings: settings)
        }
        checkRisk(of: offer, recordUID: id, accepted: accepted, onCard: onCard)
    }

    /// Aplica `change` ao registro da oferta e salva. Sem registro (oferta simulada) ou sem banco, não faz nada.
    private func saveToHistory(_ uid: UUID?, _ change: (OfferRecord) -> Void) {
        guard let uid, let modelContext, let record = OfferRecord.record(uid: uid, in: modelContext) else { return }
        change(record)
        modelContext.saveReporting("risco da oferta")
    }

    @ObservationIgnored private var riskTask: Task<Void, Never>?
    @ObservationIgnored private var riskGeneration = 0
    /// Checagens de corrida aceita. Outra oferta não as cancela, só Parar.
    @ObservationIgnored private var acceptedRiskTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var recentAlerts: [String: Date] = [:]
    /// A consulta do destino da última oferta ainda não voltou.
    @ObservationIgnored private var riskPending = false
    /// Segundos até o cartão desistir de "conferindo o trajeto". Premissa minha, a confirmar no aparelho.
    private static let routeCheckDeadline: Double = 20

    /// Simula uma oferta a partir de texto colado. Serve para validar parser e cálculo sem sair de casa.
    func analyzeManual(text: String) -> Bool {
        let lines = text.components(separatedBy: .newlines)
        guard let offer = OfferParser.parse(lines: lines) else { return false }
        handle(.init(offer: offer, rawText: text), simulated: true)
        return true
    }
}
