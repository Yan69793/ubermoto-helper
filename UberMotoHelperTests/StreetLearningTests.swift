import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

final class StreetLearningTests: XCTestCase {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()
    let day0 = StreetLearning.trialStart.addingTimeInterval(13 * 3600)      // 18h do primeiro dia

    func plus(_ minutes: Double, day: Int = 0) -> Date { day0.addingTimeInterval(Double(day) * 86_400 + minutes * 60) }
    func trip(_ date: Date, _ fare: Double = 20) -> TripFigure { TripFigure(date: date, fare: fare, km: nil, durationSec: nil, surge: nil) }
    func watch(_ a: Date, _ b: Date) -> WatchSegment { WatchSegment(start: a, end: b, reason: nil) }
    func offer(_ date: Date, fare: Double, km: Double, min: Double) -> StreetLearning.Offer {
        .init(date: date, offer: ParsedOffer(fare: fare, pickupKm: 1, tripKm: km - 1, pickupMin: 2, tripMin: min - 2))
    }
    /// Os ajustes dele desde 30/12.
    var settings: CostSettings {
        var s = CostSettings(costPerKm: 0.44, minRevenuePerKm: 1.40, minRevenuePerHour: 40, minProfitPerHour: 32)
        s.limits.minFare = 10
        s.limits.minPerKm = 1.40
        return s
    }

    func testTrialStartIsFiveInTheMorningInRio() {
        XCTAssertEqual(cal.dateComponents([.year, .month, .day, .hour], from: StreetLearning.trialStart),
                       DateComponents(year: 2027, month: 1, day: 2, hour: 5))
    }

    func testTimeAtHomeStaysOutOfTheWeek() {
        // Online e lendo das 18h às 22h, com viagens só das 20h às 20h40: 55 min de rua.
        let trips = [trip(plus(120)), trip(plus(160), 27)]
        let street = StreetLearning.street(sessions: WorkPace.sessions(trips), shifts: [], now: plus(300))
        let w = StreetLearning.week(trips: trips, street: street, watch: [watch(plus(0), plus(240))], now: plus(300))
        XCTAssertEqual(w.streetHours, 55.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(w.readHours, 55.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(w.readAwayHours, 4 - 55.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(w.trips, 2)
        XCTAssertEqual(w.grossPerHour ?? 0, 47 / (55.0 / 60), accuracy: 1e-9)
    }

    func testMarkedShiftAddsTheWaitWithoutCountingTwice() {
        let trips = [trip(plus(120)), trip(plus(160))]
        let shift = WorkShift(start: plus(60), end: plus(170), costPerKm: 0.44)
        let street = StreetLearning.street(sessions: WorkPace.sessions(trips), shifts: [shift], now: plus(300))
        XCTAssertEqual(StreetLearning.hours(street), 115.0 / 60, accuracy: 1e-9)       // 60 a 175
    }

    func testForgottenShiftIsNotStreet() {
        let open = WorkShift(start: plus(0), costPerKm: 0.44)
        XCTAssertEqual(StreetLearning.hours(StreetLearning.street(sessions: [], shifts: [open], now: plus(120))), 2, accuracy: 1e-9)
        XCTAssertTrue(StreetLearning.street(sessions: [], shifts: [open], now: plus(17 * 60)).isEmpty)
    }

    func testReadingOffLowersTheShare() {
        let trips = [trip(plus(0)), trip(plus(45))]
        let street = StreetLearning.street(sessions: WorkPace.sessions(trips), shifts: [], now: plus(100))
        let w = StreetLearning.week(trips: trips, street: street, watch: [watch(plus(0), plus(15))], now: plus(100))
        XCTAssertEqual(w.readShare ?? 0, 0.25, accuracy: 1e-9)
    }

    // MARK: Régua escondida

    /// Em cada dia, 4 h de turno com leitura viva e uma oferta a cada `every` min, alternando boa e fraca.
    func scene(days: Int, every: Double, firstDay: Int = 0) -> (offers: [StreetLearning.Offer], street: [DateInterval], watch: [WatchSegment]) {
        var offers: [StreetLearning.Offer] = [], street: [DateInterval] = [], alive: [WatchSegment] = []
        for d in firstDay..<(firstDay + days) {
            street.append(DateInterval(start: plus(0, day: d), end: plus(240, day: d)))
            alive.append(watch(plus(0, day: d), plus(240, day: d)))
            for (i, m) in stride(from: 1.0, to: 240, by: every).enumerated() {
                // Boa: R$ 15, 6 km, 15 min = R$ 49/h líquidos. Fraca: R$ 12 em 10 km e 20 min = R$ 22,8/h, a R$ 1,20/km.
                offers.append(i % 4 == d % 4 ? offer(plus(m, day: d), fare: 15 + Double(i) / 100, km: 6, min: 15)
                                             : offer(plus(m, day: d), fare: 12 + Double(i) / 100, km: 10, min: 20))
            }
        }
        return (offers, street, alive)
    }

    func run(_ s: (offers: [StreetLearning.Offer], street: [DateInterval], watch: [WatchSegment]), today: Int) -> StreetLearning.Trial {
        StreetLearning.trial(offers: s.offers, street: s.street, watch: s.watch, current: settings,
                             now: plus(0, day: today), calendar: cal)
    }

    func testFewOffersProposesTheLowerRule() {
        let t = run(scene(days: 12, every: 25), today: 12)
        XCTAssertEqual(t.verdict, .proposed)
        XCTAssertEqual(t.days, 12)
        XCTAssertNil(t.nextCheck)
        for c in t.comparisons {
            XCTAssertGreaterThan(c.low, 0)
            XCTAssertTrue(c.low - 1e-9 <= c.candidate - c.current && c.candidate - c.current <= c.high + 1e-9)
        }
    }

    func testManyOffersNeverProposesTheLowerRule() {
        // Uma oferta por minuto: pegar a fraca custa a boa que vem logo atrás.
        let t = run(scene(days: 12, every: 1), today: 12)
        XCTAssertNotEqual(t.verdict, .proposed)
        XCTAssertLessThan(t.comparisons.last!.high, 0)
    }

    func testNothingIsDecidedBeforeTheCheckpoint() {
        let t = run(scene(days: 9, every: 25), today: 9)
        XCTAssertEqual(t, .init(verdict: .collecting, days: 9, nextCheck: 10))
    }

    func testTodayOnlyCountsWhenItEnds() {
        XCTAssertEqual(run(scene(days: 10, every: 25), today: 9).days, 9)
    }

    func testDaysUsedToChooseTheRuleAreNotProof() {
        XCTAssertEqual(run(scene(days: 12, every: 25, firstDay: -12), today: 1).days, 0)
    }

    func testOffersAtHomeOrWithoutReadingDoNotCount() {
        var s = scene(days: 12, every: 25)
        s.street = []
        XCTAssertEqual(run(s, today: 12).days, 0)
        s = scene(days: 12, every: 25)
        s.watch = []
        XCTAssertEqual(run(s, today: 12).days, 0)
    }

    func testSameDataGivesTheSameAnswer() {
        let s = scene(days: 12, every: 25)
        XCTAssertEqual(run(s, today: 12), run(s, today: 12))
    }

    func testAnswerDoesNotChangeBetweenCheckpoints() {
        XCTAssertEqual(run(scene(days: 19, every: 25), today: 19).comparisons, run(scene(days: 10, every: 25), today: 10).comparisons)
    }

    func testWithoutProofTheRuleIsDroppedAtTheLastCheckpoint() {
        // Só ofertas que as duas réguas aceitam: nenhuma diferença.
        var s = scene(days: 30, every: 25)
        s.offers = s.offers.filter { $0.offer.fare >= 15 }
        s.offers += (0..<30).flatMap { d in (0..<3).map { offer(plus(200 + Double($0) * 5, day: d), fare: 16 + Double($0), km: 6, min: 15) } }
        XCTAssertEqual(run(s, today: 20).verdict, .collecting)
        XCTAssertEqual(run(s, today: 20).nextCheck, 30)
        XCTAssertEqual(run(s, today: 30).verdict, .discarded)
    }

    func testRuleAlreadyInUse() {
        let s = scene(days: 12, every: 25)
        var mine = StreetLearning.candidate(from: settings)
        mine.minRevenuePerKm = stride(from: 1.4, to: 0.52, by: -0.05).reduce(1.4) { sum, _ in sum - 0.05 }     // pelos botões
        XCTAssertEqual(mine.minRevenuePerKm, 0.5, accuracy: 1e-9)
        let t = StreetLearning.trial(offers: s.offers, street: s.street, watch: s.watch, current: mine, now: plus(0, day: 12), calendar: cal)
        XCTAssertEqual(t.verdict, .inUse)
    }

    func testCandidateKeepsTheOtherLimits() {
        var s = settings
        s.limits.maxPickupKm = 4
        s.limits.avoidedBairros = ["Bangu"]
        let c = StreetLearning.candidate(from: s)
        XCTAssertEqual(c.limits.minFare, 10)
        XCTAssertEqual(c.limits.maxPickupKm, 4)
        XCTAssertEqual(c.limits.avoidedBairros, ["Bangu"])
        XCTAssertEqual(c.limits.minPerKm, 0)
    }

    // MARK: Marcação pelo relógio

    func shifts(_ data: Data?) throws -> [WorkShift] { try JSONDecoder().decode([WorkShift].self, from: XCTUnwrap(data)) }

    func testStartAndEndFromTheWatch() throws {
        let a = ShiftMark.start(Data(), now: plus(0.5), costPerKm: 0.44)
        XCTAssertEqual(a.outcome, .started(plus(0)))
        let again = ShiftMark.start(try XCTUnwrap(a.data), now: plus(30), costPerKm: 0.44)
        XCTAssertNil(again.data)
        XCTAssertEqual(again.outcome, .alreadyOpen(since: plus(0)))
        let b = ShiftMark.end(try XCTUnwrap(a.data), now: plus(90.9))
        XCTAssertEqual(b.outcome, .ended(start: plus(0), end: plus(90)))
        XCTAssertEqual(try shifts(b.data).count, 1)
        XCTAssertEqual(try shifts(b.data)[0].end, plus(90))
        XCTAssertEqual(try shifts(b.data)[0].costPerKm, 0.44)
        XCTAssertEqual(ShiftMark.end(try XCTUnwrap(b.data), now: plus(95)).outcome, .nothingOpen)
    }

    func testQuickTapsDoNotOverlap() throws {
        let a = ShiftMark.start(Data(), now: plus(0.1), costPerKm: 0.44)
        let b = ShiftMark.end(try XCTUnwrap(a.data), now: plus(0.5))
        let c = ShiftMark.start(try XCTUnwrap(b.data), now: plus(0.8), costPerKm: 0.44)
        let all = try shifts(c.data)
        XCTAssertEqual(all.count, 2)
        XCTAssertFalse(all[0].overlaps(all[1]))
    }

    func testUnreadableShiftsAreNeverOverwritten() {
        let broken = Data("x".utf8)
        XCTAssertNil(ShiftMark.start(broken, now: plus(0), costPerKm: 1).data)
        XCTAssertEqual(ShiftMark.start(broken, now: plus(0), costPerKm: 1).outcome, .unreadable)
        XCTAssertNil(ShiftMark.end(broken, now: plus(0)).data)
    }
}
