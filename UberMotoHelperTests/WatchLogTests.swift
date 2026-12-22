import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Trechos em que a leitura esteve viva. Buraco nunca pode virar tempo vigiado.
final class WatchLogTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func testBatchesExtendTheSameSegment() {
        var log = WatchLog()
        XCTAssertTrue(log.seen(at: t0))
        for s in stride(from: 10.0, through: 60, by: 10) { XCTAssertFalse(log.seen(at: at(s))) }
        XCTAssertEqual(log.segments, [WatchSegment(start: t0, end: at(60), reason: nil)])
    }

    func testGapOpensAnotherSegmentAndIsNotCounted() {
        var log = WatchLog()
        log.seen(at: t0)
        XCTAssertFalse(log.seen(at: at(60)), "tela parada manda um lote por minuto e continua viva")
        log.seen(at: at(150))                   // no limite ainda é o mesmo trecho
        XCTAssertTrue(log.seen(at: at(241)))
        XCTAssertEqual(log.segments, [WatchSegment(start: t0, end: at(150), reason: "sem quadros"),
                                      WatchSegment(start: at(241), end: at(241), reason: nil)])
    }

    func testCloseKeepsTheFirstReason() {
        var log = WatchLog()
        log.seen(at: t0)
        XCTAssertTrue(log.close(.droppedByUser, at: at(5)))
        XCTAssertFalse(log.close(.stopped, at: at(5)), "o stop() que vem depois da queda não troca o motivo")
        XCTAssertEqual(log.segments, [WatchSegment(start: t0, end: at(5), reason: "queda a pedido")])
    }

    func testLateCloseDoesNotStretchTheSegment() {
        var log = WatchLog()
        log.seen(at: t0)
        log.close(.stopped, at: at(600))
        XCTAssertEqual(log.segments, [WatchSegment(start: t0, end: t0, reason: "sem quadros")])
    }

    func testTerminatedAppKeepsItsReasonAndTheLastSeenTime() {
        var log = WatchLog()
        log.seen(at: t0)
        log.close(.terminated, at: at(3_600))
        XCTAssertEqual(log.segments, [WatchSegment(start: t0, end: t0, reason: "app encerrado")])

        var quick = WatchLog()
        quick.seen(at: t0)
        quick.close(.terminated, at: at(10))
        XCTAssertEqual(quick.segments.first?.end, t0, "reabrir rápido não conta o tempo com o app morto")
    }

    func testClockGoingBackOpensAnotherSegment() {
        var log = WatchLog()
        log.seen(at: t0)
        XCTAssertTrue(log.seen(at: at(-100)))
        XCTAssertEqual(log.segments.first?.end, t0)
    }

    func testCloseWithoutSegmentDoesNothing() {
        var log = WatchLog()
        XCTAssertFalse(log.close(.onScreen, at: t0))
        XCTAssertTrue(log.segments.isEmpty)
    }
}
