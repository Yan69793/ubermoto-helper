import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

final class ShiftStatsTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1_700_000_000)

    func sample(_ fare: Double, _ km: Double?, _ seconds: Int?) -> ShiftStats.Sample {
        .init(trip: TripFigure(date: start, fare: fare, km: km, durationSec: seconds, surge: nil),
              origin: "  meier ", destination: nil, assumedDay: false)
    }

    func testWeightedMarginRequiresBothValuesOnSameRecord() {
        let s = ShiftStats([sample(10, 2, 600), sample(20, 6, 1200), sample(100, nil, 60), sample(90, 3, nil)], cost: 0.5)
        XCTAssertEqual(s.gross, 220)
        XCTAssertEqual(s.completeCount, 2)
        XCTAssertEqual(s.marginPerPaidHour, 52)
        XCTAssertNil(ShiftStats([sample(1, nil, 60), sample(3, 4, nil)], cost: 1).marginPerPaidHour)
    }

    func testShiftUsesMeterOnlyOnceAndExcludesEnd() {
        let end = start.addingTimeInterval(3600)
        let shift = WorkShift(start: start, end: end, initialKm: 100, finalKm: 120, costPerKm: 0.5)
        XCTAssertEqual(shift.net(for: ShiftStats([sample(15, 8, 900)], cost: 0.5)), 5)
        XCTAssertNil(shift.net(for: ShiftStats([sample(15, 30, 900)], cost: 0.5)))
        XCTAssertTrue(shift.contains(start, now: end))
        XCTAssertFalse(shift.contains(end, now: end))
        XCTAssertFalse(shift.overlaps(WorkShift(start: end, costPerKm: 1)))
        XCTAssertTrue(shift.overlaps(WorkShift(start: start, costPerKm: 1)))
    }

    func testMapDoesNotGuessUnknownNeighborhood() {
        let s = [sample(9, 6, 600)]
        XCTAssertEqual(ShiftStats.centers.count, 163)
        XCTAssertEqual(ShiftStats.grouped(s, by: .origin, cost: 1, calendar: .current).first?.id, "Méier")
        XCTAssertTrue(ShiftStats.grouped(s, by: .destination, cost: 1, calendar: .current).isEmpty)
        XCTAssertNil(ShiftStats.centers["bairro fictício"])
    }
}
