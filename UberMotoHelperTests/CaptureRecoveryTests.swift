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
        @MainActor func failResume() {
            isResuming = false
            canResume = true
            onStateChange?(.failed("falha de teste"))
            onCaptureLost?(true, false)
        }
    }

    private func make(_ capture: FakeCapture) -> MonitorController {
        MonitorController(dependencies: .init(clearCaptureStopped: {}, notifyCaptureStopped: { _ in },
                                              requestAuthorization: {}),
                          capture: capture)
    }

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
        let monitor = make(capture)
        capture.drop(byUser: true)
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
            XCTAssertEqual(capture.resumes, 1)
            XCTAssertEqual(capture.starts, 0)

            let picker = expectation(description: "seletor aberto")
            capture.onStart = { picker.fulfill() }
            capture.failResume()
            await fulfillment(of: [picker], timeout: 1)
            XCTAssertEqual(capture.starts, 1)
            XCTAssertEqual(monitor.state, .picking)
        }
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
