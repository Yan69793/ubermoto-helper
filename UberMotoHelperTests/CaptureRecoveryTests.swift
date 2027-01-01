import CoreVideo
import XCTest
@testable import UberMotoHelper

/// Queda e religamento com a captura trocada por uma falsa. Prova a decisão do app, não o ScreenCaptureKit.
@MainActor
final class CaptureRecoveryTests: XCTestCase {

    private final class FakeCapture: CaptureControlling {
        var onFrame: (@Sendable (CVPixelBuffer) -> Void)?
        var onStateChange: (@MainActor (ScreenCaptureService.State) -> Void)?
        var onCaptureLost: (@MainActor (_ afterResume: Bool, _ byUser: Bool) -> Void)?
        var onCaptureError: (@MainActor (CaptureFailure.Moment, _ domain: String, _ code: Int) -> Void)?
        var onFrameStats: (@Sendable (ScreenCaptureService.FrameStats) -> Void)?
        @MainActor var canResume = true
        @MainActor var isResuming = false
        @MainActor var starts = 0
        @MainActor var resumes = 0
        @MainActor var onStart: (() -> Void)?

        @MainActor func start() { starts += 1; isResuming = false; onStateChange?(.picking); onStart?() }
        @MainActor func stop() { canResume = false; onStateChange?(.idle) }
        @MainActor func resume() -> Bool { resumes += 1; isResuming = true; canResume = false; return true }

        @MainActor func drop(byUser: Bool = false) {
            onStateChange?(.failed("queda de teste"))
            onCaptureLost?(false, byUser)
        }
        @MainActor func finishResume() { isResuming = false; onStateChange?(.running) }
        @MainActor func failResume() {
            isResuming = false
            canResume = true
            onStateChange?(.failed("falha de teste"))
            onCaptureLost?(true, false)
        }
    }

    private func make(_ capture: FakeCapture, active: Bool = true, patience: TimeInterval = 60,
                      onClear: @escaping @MainActor () -> Void = {},
                      onAcknowledge: @escaping @MainActor () -> Void = {},
                      onWarning: @escaping @MainActor (TimeInterval?) -> Void = { _ in },
                      upcoming: Bool = false,
                      lowPower: @escaping @MainActor () -> Bool = { false },
                      watch: WatchStore = WatchStore(directory: nil)) -> MonitorController {
        MonitorController(dependencies: .init(clearCaptureStopped: onClear, acknowledgeCaptureStopped: onAcknowledge,
                                              notifyCaptureStopped: onWarning,
                                              hasUpcomingStoppedNotice: { upcoming },
                                              requestAuthorization: {}, notificationProblem: { nil },
                                              isLowPower: lowPower,
                                              isAppActive: { active },
                                              resumePatience: patience),
                          capture: capture, watch: watch)
    }

    /// Deixa rodar os `Task` que o controlador abriu na main antes de conferir que nada aconteceu.
    private func settle() async { try? await Task.sleep(for: .milliseconds(100)) }

    func testOpeningAppAfterRecentDropResumesOnce() {
        let capture = FakeCapture()
        let monitor = make(capture)
        capture.drop()
        monitor.openedByDriver()
        monitor.openedByDriver()
        XCTAssertEqual(capture.resumes, 1)
    }

    func testOpeningAppWithoutDropDoesNothing() {
        let capture = FakeCapture()
        make(capture).openedByDriver()
        XCTAssertEqual(capture.resumes, 0)
    }

    func testOldDropIsNotResumedOnOpen() {
        let capture = FakeCapture()
        let monitor = make(capture)
        capture.drop()
        monitor.openedByDriver(now: Date.now.addingTimeInterval(31 * 60))
        XCTAssertEqual(capture.resumes, 0)
    }

    func testStopFromSystemIsNotResumedOnOpen() {
        let capture = FakeCapture()
        var warnings = 0
        let monitor = make(capture, onWarning: { _ in warnings += 1 })
        capture.drop(byUser: true)
        XCTAssertEqual(monitor.state, .idle)
        XCTAssertFalse(capture.canResume)
        XCTAssertEqual(warnings, 0)
        capture.canResume = true
        monitor.openedByDriver()
        XCTAssertEqual(capture.resumes, 0)
    }

    /// Encerrada pelo controle do sistema com o Uber na frente: para, não religa e avisa. Sem limpar antes: o iOS apaga
    /// em outra thread e poderia levar junto as repetições recém-agendadas.
    func testStopFromSystemInBackgroundWarnsOnce() {
        let capture = FakeCapture()
        var log: [String] = []
        let monitor = make(capture, active: false, onClear: { log.append("limpa") },
                           onWarning: { log.append($0 == nil ? "avisa" : "agenda") })
        capture.finishResume()
        log = []
        capture.drop(byUser: true)
        XCTAssertEqual(monitor.state, .idle)
        XCTAssertEqual(log, ["avisa"])
        capture.canResume = true
        monitor.openedByDriver()
        XCTAssertEqual(capture.resumes, 0, "pedido de parar não religa sozinho")
    }

    /// O Monitor dizia só "Parado" depois da queda, igual a quem nunca ligou (29/12).
    func testScreenSaysTheSystemEndedTheCaptureUntilItIsBackOrStopped() {
        let capture = FakeCapture()
        let monitor = make(capture)
        XCTAssertNil(monitor.endedBySystemAt)
        capture.finishResume()
        capture.drop(byUser: true)
        XCTAssertEqual(monitor.state, .idle)
        XCTAssertNotNil(monitor.endedBySystemAt)
        capture.finishResume()
        XCTAssertNil(monitor.endedBySystemAt, "voltou")
        capture.drop(byUser: true)
        monitor.stop()
        XCTAssertNil(monitor.endedBySystemAt, "parada no botão não é queda")
    }

    // MARK: Trechos de leitura viva

    /// Cada jeito de parar fecha o trecho com o motivo certo, e lote que chega depois não abre outro.
    func testWatchedTimeIsRecordedOnlyWhileReading() async {
        let capture = FakeCapture()
        let store = WatchStore(directory: nil)
        let monitor = make(capture, active: false, watch: store)
        func batch() async { capture.onFrameStats?(.init(complete: 1)); await settle() }
        func reasons() -> [String?] { store.all().segments.map(\.reason) }

        await batch()
        XCTAssertEqual(reasons(), [], "captura desligada")
        monitor.appBecameActive(false)
        capture.finishResume()
        await batch()
        XCTAssertEqual(reasons(), [nil])
        capture.drop()
        await batch()
        XCTAssertEqual(reasons(), ["queda"])

        capture.finishResume()
        await batch()
        capture.drop(byUser: true)              // chama stop() por dentro
        XCTAssertEqual(reasons(), ["queda", "queda a pedido"])

        capture.finishResume()
        await batch()
        monitor.stop()
        XCTAssertEqual(reasons().last, "parada")

        capture.finishResume()
        await batch()
        monitor.appBecameActive(true)
        await batch()
        XCTAssertEqual(reasons(), ["queda", "queda a pedido", "parada", "app na tela"])
    }

    // MARK: Vigia de silêncio

    func testSilenceWarningIsPushedWhileFramesArriveAndNotAfterDrop() {
        let capture = FakeCapture()
        var warnings: [TimeInterval?] = []
        let monitor = make(capture, onWarning: { warnings.append($0) })
        monitor.framesArrived(at: .now)
        XCTAssertTrue(warnings.isEmpty, "sem captura ligada não há o que vigiar")
        capture.finishResume()
        XCTAssertEqual(warnings, [MonitorController.silenceLimit], "subiu: o aviso já fica agendado")
        let start = Date.now
        monitor.framesArrived(at: start.addingTimeInterval(10))
        XCTAssertEqual(warnings.count, 1, "lote perto do anterior não reagenda")
        monitor.framesArrived(at: start.addingTimeInterval(40))
        XCTAssertEqual(warnings.count, 2)
        capture.drop()
        let afterDrop = warnings.count
        monitor.framesArrived(at: start.addingTimeInterval(80))
        XCTAssertEqual(warnings.count, afterDrop, "lote que fecha o stream não adia o aviso da queda")
        XCTAssertEqual(warnings.last, .some(15))
    }

    /// O aviso agendado sai `silenceLimit` depois de armado, mesmo que o último quadro seja mais novo. Voltou quadro
    /// depois disso, ele some da Central, e antes disso não é tocado. Os lotes vêm a cada 10 s, como na captura.
    func testFramesAfterSilenceRemoveTheWarning() {
        let limit = MonitorController.silenceLimit
        for (gap, fired) in [(57.0, false), (limit - 25, false), (limit - 15, true), (limit + 20, true)] {
            let capture = FakeCapture()
            var clears = 0
            var arms = 0
            let monitor = make(capture, onClear: { clears += 1 }, onWarning: { _ in arms += 1 })
            capture.finishResume()
            let start = Date.now
            for batch in [10.0, 20] { monitor.framesArrived(at: start.addingTimeInterval(batch)) }   // ainda não renovam
            clears = 0
            arms = 0
            monitor.framesArrived(at: start.addingTimeInterval(20 + gap))
            XCTAssertEqual(clears, fired ? 1 : 0, "pausa de \(gap) s")
            XCTAssertEqual(arms, 1, "o vigia é rearmado depois da pausa")
        }
    }

    /// O estado diz "ligada" e o stream morreu calado: o toque abre o seletor. Com quadro recente, não.
    func testTapOnWarningRestartsOnlySilentCapture() async {
        for silent in [true, false] {
            let capture = FakeCapture()
            let monitor = make(capture)
            capture.finishResume()
            // O aviso pode sair com menos que o limite desde o último quadro, e o toque tem de valer já nessa hora.
            monitor.framesArrived(at: Date.now.addingTimeInterval(silent ? -(MonitorController.silenceLimit - 40) : 0))
            let picker = expectation(description: "seletor, silêncio \(silent)")
            picker.isInverted = !silent
            capture.onStart = { picker.fulfill() }
            monitor.restartFromNotification()
            await fulfillment(of: [picker], timeout: silent ? 10 : 3)
            XCTAssertEqual(capture.starts, silent ? 1 : 0)
        }
    }

    /// Toque com o app ainda fora da frente (tela bloqueada): não abre o seletor às cegas e não deixa o aviso sumir.
    func testTapOnSilentCaptureOutsideTheAppWarnsAgain() async {
        let capture = FakeCapture()
        let again = expectation(description: "avisa de novo, na hora")
        let monitor = make(capture, active: false, onWarning: { if $0 == nil { again.fulfill() } })
        capture.finishResume()
        monitor.framesArrived(at: Date.now.addingTimeInterval(-MonitorController.silenceLimit))
        monitor.restartFromNotification()
        await fulfillment(of: [again], timeout: 10)
        XCTAssertEqual(capture.starts, 0)
    }

    // MARK: Repetições do aviso

    /// O que estaria agendado no iPhone: o mesmo identificador substitui, e limpar tira todos.
    @MainActor private final class Scheduled {
        private(set) var waits: [String: TimeInterval] = [:]
        private(set) var log: [String] = []
        func warn(_ delay: TimeInterval?) {
            log.append("agenda")
            for item in CaptureNotice.schedule(after: delay) { waits[item.id] = item.delay ?? 0 }
        }
        func clear() { log.append("limpa"); CaptureNotice.allIDs.forEach { waits[$0] = nil } }
        func acknowledge() { log.append("atende"); waits[CaptureNotice.stoppedID] = nil }
        func restartLog() { log = [] }
        var sorted: [TimeInterval] { waits.values.sorted() }
    }

    private func make(_ capture: FakeCapture, active: Bool = true, scheduled: Scheduled) -> MonitorController {
        make(capture, active: active, onClear: { scheduled.clear() }, onAcknowledge: { scheduled.acknowledge() },
             onWarning: { scheduled.warn($0) })
    }

    func testDropSchedulesTheRepeatsAndCaptureBackCancelsThem() {
        let capture = FakeCapture()
        let scheduled = Scheduled()
        let monitor = make(capture, scheduled: scheduled)
        let limit = MonitorController.silenceLimit
        capture.finishResume()
        XCTAssertEqual(scheduled.sorted, [limit, limit + 600, limit + 1_200], "o stream pode morrer sem avisar o app")
        capture.drop()
        XCTAssertEqual(scheduled.sorted, [15, 615, 1_215])
        monitor.openedByDriver()
        scheduled.restartLog()
        capture.finishResume()
        XCTAssertEqual(scheduled.log, ["limpa", "agenda"], "as da queda saem antes de o vigia armar as dele")
        XCTAssertEqual(scheduled.sorted, [limit, limit + 600, limit + 1_200])
    }

    func testStopCancelsTheRepeats() {
        for dropped in [true, false] {
            let capture = FakeCapture()
            let scheduled = Scheduled()
            let monitor = make(capture, scheduled: scheduled)
            capture.finishResume()
            if dropped { capture.drop() }
            XCTAssertEqual(scheduled.waits.count, 3)
            monitor.stop()
            XCTAssertEqual(scheduled.waits, [:], "caída antes de parar: \(dropped)")
        }
    }

    /// Encerrada pelo sistema (tela apagada): com o Uber na frente a série recomeça, com o app na tela não sobra nada.
    func testStopFromSystemSchedulesTheRepeatsOnlyAwayFromTheApp() {
        for away in [true, false] {
            let capture = FakeCapture()
            let scheduled = Scheduled()
            let monitor = make(capture, active: !away, scheduled: scheduled)
            capture.finishResume()
            capture.drop(byUser: true)
            XCTAssertEqual(scheduled.sorted, away ? [0, 600, 1_200] : [])
            XCTAssertEqual(monitor.state, .idle)
        }
    }

    func testFramesAfterSilenceCancelTheRepeatsOfThatSilence() {
        let capture = FakeCapture()
        let scheduled = Scheduled()
        let monitor = make(capture, scheduled: scheduled)
        capture.finishResume()
        scheduled.restartLog()
        monitor.framesArrived(at: Date.now.addingTimeInterval(MonitorController.silenceLimit + 20))
        XCTAssertEqual(scheduled.log, ["limpa", "agenda"])
    }

    /// Tocou no aviso e saiu do seletor sem escolher: a leitura continua desligada, e o silêncio aqui seria o erro.
    func testPickerLeftWithoutChoosingKeepsTheRepeats() async {
        let capture = FakeCapture()
        let scheduled = Scheduled()
        let monitor = make(capture, active: false, scheduled: scheduled)
        capture.finishResume()
        capture.drop(byUser: true)
        await monitor.start()
        XCTAssertEqual(monitor.state, .picking)
        XCTAssertEqual(scheduled.sorted, [600, 1_200], "o aviso imediato já foi atendido")
        capture.onStateChange?(.idle)
        XCTAssertEqual(scheduled.sorted, [600, 1_200])
        scheduled.restartLog()
        capture.finishResume()
        XCTAssertEqual(scheduled.log, ["limpa", "agenda"])
    }

    /// Botão da aba Monitor: só com a captura caída e aviso por tocar, e cala tudo.
    func testSilenceIsOfferedWhileDownAndCancelsEverything() async {
        let capture = FakeCapture()
        let scheduled = Scheduled()
        let monitor = make(capture, scheduled: scheduled)
        XCTAssertFalse(monitor.canSilenceStoppedNotices, "nunca ligada")
        capture.finishResume()
        XCTAssertFalse(monitor.canSilenceStoppedNotices, "ligada já tem o Parar")
        capture.drop()
        XCTAssertTrue(monitor.canSilenceStoppedNotices)
        await monitor.start()
        XCTAssertFalse(monitor.canSilenceStoppedNotices, "com o seletor aberto o botão é o Parar")
        capture.onStateChange?(.idle)
        XCTAssertTrue(monitor.canSilenceStoppedNotices, "saiu do seletor sem escolher: as repetições continuam")
        monitor.stop()
        XCTAssertFalse(monitor.canSilenceStoppedNotices)
        XCTAssertEqual(scheduled.waits, [:])
    }

    func testSilenceAfterStopFromSystemOnlyWhenSomethingWillRing() {
        for away in [true, false] {
            let capture = FakeCapture()
            let monitor = make(capture, active: !away)
            capture.finishResume()
            capture.drop(byUser: true)
            XCTAssertEqual(monitor.canSilenceStoppedNotices, away)
        }
    }

    /// O iOS encerrou o app depois da queda: as repetições agendadas continuam e precisam do botão no processo novo.
    func testSilenceIsOfferedForNoticesLeftByAnEarlierProcess() {
        var cleared = 0
        let monitor = make(FakeCapture(), onClear: { cleared += 1 }, upcoming: true)
        XCTAssertTrue(monitor.canSilenceStoppedNotices)
        monitor.stop()
        XCTAssertEqual(cleared, 1)
        XCTAssertFalse(monitor.canSilenceStoppedNotices)
    }

    // MARK: Conferir leitura

    /// O que o comando dos Atalhos pergunta. Stream calado além do vigia conta como desligado, mesmo com o estado "ligada".
    func testReadingIsOnlyOnWithFreshFrames() {
        let capture = FakeCapture()
        let monitor = make(capture)
        XCTAssertFalse(monitor.isReading())
        XCTAssertFalse(ReadingCheck.shared.isReading(), "o comando pergunta ao controlador em uso")
        capture.finishResume()
        XCTAssertTrue(monitor.isReading())
        XCTAssertTrue(ReadingCheck.shared.isReading())
        XCTAssertTrue(monitor.isReading(at: Date.now.addingTimeInterval(MonitorController.silenceLimit - 10)))
        XCTAssertFalse(monitor.isReading(at: Date.now.addingTimeInterval(MonitorController.silenceLimit + 10)))
        capture.onStateChange?(.picking)
        XCTAssertFalse(monitor.isReading(), "com o seletor aberto nada é lido")
        capture.finishResume()
        capture.drop()
        XCTAssertFalse(monitor.isReading())
    }

    // MARK: Pouca Energia

    func testDropRecordsLowPowerAtThatMoment() {
        for (lowPower, word) in [(true, "ligada"), (false, "desligada")] {
            let capture = FakeCapture()
            let monitor = make(capture, lowPower: { lowPower })
            capture.onCaptureError?(.drop, "com.apple.ScreenCaptureKit.SCStreamErrorDomain", CaptureFailure.userStoppedCode)
            XCTAssertEqual(MetricsStore.shared.today().dropTimes?.last?.hasSuffix(", Pouca Energia \(word))"), true)
            _ = monitor
        }
    }

    func testNotificationProblemIsShownAndClears() async {
        var answer: NotificationProblem? = .denied
        let monitor = MonitorController(dependencies: .init(clearCaptureStopped: {}, notificationProblem: { answer }),
                                        capture: FakeCapture())
        XCTAssertNil(monitor.notificationProblem)
        monitor.refreshNotificationProblem()
        await settle()
        XCTAssertEqual(monitor.notificationProblem, .denied)
        answer = nil
        monitor.refreshNotificationProblem()
        await settle()
        XCTAssertNil(monitor.notificationProblem)
    }

    func testOpeningAppAfterStopDoesNothing() {
        let capture = FakeCapture()
        let monitor = make(capture)
        capture.drop()
        monitor.stop()
        capture.canResume = true
        monitor.openedByDriver()
        XCTAssertEqual(capture.resumes, 0)
    }

    /// Toque em "Captura parou": primeiro o religamento, o seletor só se ele falhar.
    func testNotificationTapOpensPickerOnlyAfterResumeFails() async {
        for activeFirst in [true, false] {
            let capture = FakeCapture()
            let monitor = make(capture)
            capture.drop()
            if activeFirst { monitor.openedByDriver(); monitor.restartFromNotification() }
            else { monitor.restartFromNotification(); monitor.openedByDriver() }
            await settle()
            XCTAssertEqual(capture.resumes, 1)
            XCTAssertEqual(capture.starts, 0, "o seletor não pode matar o religamento em curso")

            let picker = expectation(description: "seletor aberto")
            capture.onStart = { picker.fulfill() }
            capture.failResume()
            await fulfillment(of: [picker], timeout: 1)
            XCTAssertEqual(capture.starts, 1)
            XCTAssertEqual(monitor.state, .picking)
        }
    }

    func testNotificationTapNeverOpensPickerWhenResumeWorks() async {
        let capture = FakeCapture()
        let monitor = make(capture, patience: 0.05)
        capture.drop()
        monitor.restartFromNotification()
        capture.finishResume()
        await settle()
        await settle()
        XCTAssertEqual(capture.starts, 0)
        XCTAssertEqual(monitor.state, .running)
    }

    /// O motorista tocou o aviso e voltou ao Uber antes da falha: avisa de novo, sem seletor no fundo.
    func testResumeFailureInBackgroundWarnsInsteadOfOpeningPicker() async {
        let capture = FakeCapture()
        var warnings: [TimeInterval?] = []
        let monitor = make(capture, active: false, onWarning: { warnings.append($0) })
        capture.drop()
        monitor.restartFromNotification()
        capture.failResume()
        await settle()
        XCTAssertEqual(capture.starts, 0)
        XCTAssertEqual(warnings.count, 2)
        XCTAssertEqual(warnings.last, .some(nil), "o aviso da falha sai na hora")
    }

    func testResumeThatNeverReturnsOpensPickerAfterPatience() async {
        let capture = FakeCapture()
        let monitor = make(capture, patience: 0.05)
        let picker = expectation(description: "seletor aberto")
        capture.onStart = { picker.fulfill() }
        capture.drop()
        monitor.restartFromNotification()
        await fulfillment(of: [picker], timeout: 2)
        XCTAssertEqual(capture.starts, 1)
    }

    func testNotificationTapOpensPickerWhenResumeIsNotAllowed() async {
        let capture = FakeCapture()
        let monitor = make(capture)
        let picker = expectation(description: "seletor aberto")
        capture.onStart = { picker.fulfill() }
        capture.drop(byUser: true)
        monitor.restartFromNotification()
        await fulfillment(of: [picker], timeout: 1)
        XCTAssertEqual(capture.resumes, 0)
    }
}
