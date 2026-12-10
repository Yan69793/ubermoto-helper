import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Sequências de queda, bloqueio e volta (3ª revisão de 10/12/2026).
final class DropTrackerTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    private func blind(_ e: CaptureEvent?) -> (seconds: Double, automatic: Bool)? {
        if case let .captureBack(s, a)? = e { return (s, a) }
        return nil
    }

    private func unverified(_ e: CaptureEvent?) -> Double? {
        if case let .captureBackUnverified(s, _)? = e { return s }
        return nil
    }

    /// Bloqueio com senha e avisos entregues: só conta do desbloqueio até voltar.
    func testLockThenUnlockCountsOnlyAfterUnlock() {
        var d = DropTracker()
        d.drop(at: at(0), unlocked: true)        // stream cai no instante do bloqueio
        d.locked()                               // aviso chega segundos depois
        d.unlocked(at: at(1_200))                // 20 min depois
        let e = d.back(at: at(1_204), automatic: true, passcodeKnown: true)
        XCTAssertEqual(blind(e)?.seconds ?? -1, 4, accuracy: 0.001)
        XCTAssertEqual(blind(e)?.automatic, true)
        XCTAssertFalse(d.isOpen)
    }

    /// Achado 1: app suspenso perde os dois avisos. Episódio longo não entra no tempo cego.
    func testMissedNotificationsLongEpisodeIsUnverified() {
        var d = DropTracker()
        d.drop(at: at(0), unlocked: true)
        let e = d.back(at: at(1_200), automatic: false, passcodeKnown: true)
        XCTAssertNil(blind(e))
        XCTAssertEqual(unverified(e) ?? -1, 1_200, accuracy: 0.001)
    }

    /// Queda curta com a tela em uso num iPhone com senha conhecida: conta.
    func testShortEpisodeWithKnownPasscodeCounts() {
        var d = DropTracker()
        d.drop(at: at(0), unlocked: true)
        let e = d.back(at: at(20), automatic: true, passcodeKnown: true)
        XCTAssertEqual(blind(e)?.seconds ?? -1, 20, accuracy: 0.001)
    }

    /// iPhone sem senha conhecida: nem episódio curto é confiável.
    func testUnknownPasscodeIsUnverified() {
        var d = DropTracker()
        d.drop(at: at(0), unlocked: true)
        XCTAssertNotNil(unverified(d.back(at: at(20), automatic: true, passcodeKnown: false)))
    }

    /// Achado 2: bloqueio avisado, desbloqueio não. Não vira zero medido.
    func testLockWithoutUnlockIsUnverifiedNotZero() {
        var d = DropTracker()
        d.drop(at: at(0), unlocked: true)
        d.locked()
        let e = d.back(at: at(30), automatic: false, passcodeKnown: true)
        XCTAssertNil(blind(e))
        XCTAssertEqual(unverified(e), 0)
    }

    /// Queda com a tela já bloqueada e volta logo no desbloqueio.
    func testDropWhileLockedStartsAtUnlock() {
        var d = DropTracker()
        d.drop(at: at(0), unlocked: false)
        d.unlocked(at: at(600))
        XCTAssertEqual(blind(d.back(at: at(603), automatic: true, passcodeKnown: false))?.seconds ?? -1, 3, accuracy: 0.001)
    }

    func testSecondDropDoesNotReopen() {
        var d = DropTracker()
        XCTAssertTrue(d.drop(at: at(0), unlocked: true))
        d.unlocked(at: at(10))
        XCTAssertFalse(d.drop(at: at(20), unlocked: true))   // segunda queda não reinicia a conta
        XCTAssertEqual(blind(d.back(at: at(40), automatic: true, passcodeKnown: true))?.seconds ?? -1, 30, accuracy: 0.001)
    }

    func testAbandonOnlyOnceAndBackWithoutDropIsNil() {
        var d = DropTracker()
        XCTAssertNil(d.abandon())
        XCTAssertNil(d.back(at: at(0), automatic: true, passcodeKnown: true))
        d.drop(at: at(0), unlocked: true)
        XCTAssertEqual(d.abandon(), .dropAbandoned)
        XCTAssertNil(d.abandon())
        XCTAssertFalse(d.isOpen)
    }

    /// Limite do episódio curto com senha conhecida.
    func testShortEpisodeBoundary() {
        var d = DropTracker()
        d.drop(at: at(0), unlocked: true)
        XCTAssertNotNil(blind(d.back(at: at(59), automatic: true, passcodeKnown: true)))
        d.drop(at: at(100), unlocked: true)
        XCTAssertEqual(unverified(d.back(at: at(161), automatic: true, passcodeKnown: true)) ?? -1, 61, accuracy: 0.001)
    }

    /// Desbloqueio e depois bloqueio antes da volta: sem início medido, não verificado com zero.
    func testUnlockThenLockBeforeBackIsUnverified() {
        var d = DropTracker()
        d.drop(at: at(0), unlocked: false)
        d.unlocked(at: at(10))
        d.locked()
        let e = d.back(at: at(500), automatic: true, passcodeKnown: true)
        XCTAssertNil(blind(e))
        XCTAssertEqual(unverified(e), 0)
    }

    /// 4ª revisão: desbloqueio observado, religar falha, bloqueio e desbloqueio perdidos, volta 20 min depois.
    func testLongReturnAfterObservedUnlockIsUnverified() {
        var d = DropTracker()
        d.drop(at: at(0), unlocked: false)
        d.unlocked(at: at(5))
        let e = d.back(at: at(1_205), automatic: false, passcodeKnown: true)
        XCTAssertNil(blind(e))
        XCTAssertEqual(unverified(e) ?? -1, 1_200, accuracy: 0.001)
    }

    /// Avisos fora de queda não abrem episódio.
    func testLockAndUnlockWithoutDropAreIgnored() {
        var d = DropTracker()
        d.locked()
        d.unlocked(at: at(5))
        XCTAssertFalse(d.isOpen)
        XCTAssertEqual(d, DropTracker())
    }
}
