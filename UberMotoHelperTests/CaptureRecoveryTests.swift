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
                      onWarning: @escaping @MainActor (TimeInterval?) -> Void = { _ in }) -> MonitorController {
        MonitorController(dependencies: .init(clearCaptureStopped: {}, notifyCaptureStopped: onWarning,
                                              requestAuthorization: {}, isAppActive: { active },
                                              resumePatience: patience),
                          capture: capture)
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
