import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

final class CaptureFailureTests: XCTestCase {

    private let domain = "com.apple.ScreenCaptureKit.SCStreamErrorDomain"

    func testUserStopIsRecognizedByDomainAndCode() {
        XCTAssertTrue(CaptureFailure.isUserStop(domain: domain, code: -3817))
        XCTAssertFalse(CaptureFailure.isUserStop(domain: domain, code: -3821))
        XCTAssertFalse(CaptureFailure.isUserStop(domain: "NSCocoaErrorDomain", code: -3817))
    }

    /// Sequência do iPhone em 22/12/2026: uma escolha, duas entregas quase juntas.
    func testSecondDeliveryOfTheSamePickDoesNotStartAgain() {
        var gate = StartGate()
        let first = gate.begin()
        XCTAssertNotNil(first)
        XCTAssertNil(gate.begin(), "a repetida pararia a captura que está subindo")
        gate.finish(first!)
        XCTAssertNotNil(gate.begin(), "escolha nova depois da subida continua valendo")
    }

    func testNewSessionIsNotHeldByAnOldStart() {
        var gate = StartGate()
        let old = gate.begin()!
        gate.reset()                                    // Iniciar de novo com a subida antiga presa
        XCTAssertFalse(gate.holds(old))
        let new = gate.begin()!
        gate.finish(old)                                // a antiga termina depois
        XCTAssertTrue(gate.holds(new))
        XCTAssertNil(gate.begin(), "a subida nova continua protegida")
    }

    func testLabelCarriesOnlyDomainAndCode() {
        XCTAssertEqual(CaptureFailure.label(domain: domain, code: -3802), "SCStream -3802")
        XCTAssertEqual(CaptureFailure.label(domain: "NSCocoaErrorDomain", code: 4097), "erro NSCocoaErrorDomain 4097")
    }

    func testMetricsKeepMomentAndCode() {
        var metrics = CaptureMetrics(day: "2026-12-15")
        metrics.record(.captureError(moment: .resume, label: "SCStream -3802", background: true))
        metrics.record(.captureError(moment: .resume, label: "SCStream -3802", background: true))
        metrics.record(.captureError(moment: .drop, label: "SCStream -3821", background: false))
        XCTAssertEqual(metrics.entries(.captureError).map(\.key),
                       ["religar SCStream -3802 (fundo)", "queda SCStream -3821 (frente)"])
        XCTAssertTrue(metrics.summaryLines.contains { $0.hasPrefix("Erros da captura: religar SCStream -3802 (fundo) (2)") })
    }

    func testResumeOnOpenOnlyForRecentDrop() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(ResumePolicy.allowsOnOpen(droppedAt: nil, byUser: false, now: now))
        XCTAssertTrue(ResumePolicy.allowsOnOpen(droppedAt: now.addingTimeInterval(-60), byUser: false, now: now))
        XCTAssertFalse(ResumePolicy.allowsOnOpen(droppedAt: now.addingTimeInterval(-60), byUser: true, now: now))
        XCTAssertFalse(ResumePolicy.allowsOnOpen(droppedAt: now.addingTimeInterval(-1_800), byUser: false, now: now))
        XCTAssertFalse(ResumePolicy.allowsOnOpen(droppedAt: now.addingTimeInterval(60), byUser: false, now: now))
    }
}
