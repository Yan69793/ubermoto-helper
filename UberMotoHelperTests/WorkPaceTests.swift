import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Casos sintéticos (só horário e valor). Os números de referência saem de ferramentas/porte_ritmo.py,
/// que confere o gabarito de dezembro com o histórico real fora do repositório.
final class WorkPaceTests: XCTestCase {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }()

    func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    func trip(_ date: Date, _ fare: Double) -> TripFigure {
        TripFigure(date: date, fare: fare, km: nil, durationSec: nil, surge: nil)
    }

    /// 3 h na faixa 17 a 21 com R$ 150 e 3 h na faixa 10 a 17 com R$ 90, ambas em dezembro.
    var base: [TripFigure] {
        [at(12, 20, 17), at(12, 20, 17, 45), at(12, 20, 18, 30), at(12, 20, 19, 15), at(12, 20, 19, 45)].map { trip($0, 30) } +
        [at(12, 19, 10), at(12, 19, 10, 45), at(12, 19, 11, 30), at(12, 19, 12, 15), at(12, 19, 12, 45)].map { trip($0, 18) }
    }

    func testJoinGapCountsFromEndOfPreviousTrip() {
        // 18:00 termina 18:15. 19:00 está a 45 min do fim, entra. 20:01 está a 46 min do fim de 19:00, abre outra.
        let s = WorkPace.sessions([trip(at(12, 10, 18), 10), trip(at(12, 10, 19), 10), trip(at(12, 10, 20, 1), 10)])
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[0].trips, 2)
        XCTAssertEqual(s[0].hours, 1.25, accuracy: 1e-9)
        XCTAssertEqual(s[1].hours, 0.25, accuracy: 1e-9)
    }

    func testSmallFaresDoNotStretchSessions() {
        // R$ 0 e R$ 1,34 do portal são cancelamento e taxa: não unem sessões nem contam horas.
        let s = WorkPace.sessions([trip(at(12, 10, 18), 10), trip(at(12, 10, 18, 50), 0),
                                   trip(at(12, 10, 19, 40), 1.34), trip(at(12, 10, 20, 20), 10)])
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s.reduce(0) { $0 + $1.gross }, 20)
    }

    func testMonthUsesLogicalDayOfSessionStartForHoursAndGross() {
        let trips = [trip(at(11, 30, 23, 50), 10), trip(at(12, 1, 0, 20), 20),  // sessão de 30/11 até 00:35
                     trip(at(12, 1, 2), 15),                                      // 02h de 01/12 ainda é 30/11
                     trip(at(12, 1, 6), 30)]                                      // dezembro
        let nov = WorkPace.month(trips: trips, now: at(12, 1, 4, 59), calendar: cal)
        XCTAssertEqual(nov.days, 1)
        XCTAssertEqual(nov.gross, 45, accuracy: 1e-9)
        XCTAssertEqual(nov.hours, 1.0, accuracy: 1e-9)
        let dec = WorkPace.month(trips: trips, now: at(12, 10, 12), calendar: cal)
        XCTAssertEqual(dec.days, 1)
        XCTAssertEqual(dec.gross, 30, accuracy: 1e-9)
        XCTAssertEqual(dec.hours, 0.25, accuracy: 1e-9)
        XCTAssertEqual(dec.grossPerHour ?? 0, 120, accuracy: 1e-9)
    }

    func testSessionCrossingBandBoundaryIsSplitByMinute() {
        let trips = [trip(at(12, 10, 20, 30), 10), trip(at(12, 10, 20, 50), 10), trip(at(12, 10, 21, 10), 10)]
        let r = WorkPace.bands(trips: trips, now: at(12, 11, 12), calendar: cal)
        let evening = r.bands.first { $0.startHour == 17 }!
        let night = r.bands.first { $0.startHour == 21 }!
        XCTAssertEqual(evening.hours, 0.5, accuracy: 1e-9)
        XCTAssertEqual(night.hours, 25.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(evening.gross, 20)
        XCTAssertEqual(night.gross, 10)
        XCTAssertNil(r.best, "faixas com menos de 3 h não podem ser a melhor")
    }

    func testBestBandIgnoresSmallSampleAndWindowIsExplicit() {
        // 21h a 24h rende R$ 100/h em 15 min: amostra pequena, não vence a de 17h a 21h.
        let trips = base + [trip(at(12, 18, 22), 25), trip(at(10, 1, 18), 500), trip(at(12, 21, 13), 500)]
        let now = at(12, 21, 12)
        let r = WorkPace.bands(trips: trips, now: now, calendar: cal)
        XCTAssertEqual(r.window.end, now)
        XCTAssertEqual(r.window.start, at(10, 26, 12))
        XCTAssertEqual(r.sessions, 3, "01/10 fica antes da janela e 21/12 13h depois de agora")
        XCTAssertEqual(r.best?.startHour, 17)
        XCTAssertEqual(r.best?.grossPerHour ?? 0, 50, accuracy: 1e-9)
        XCTAssertTrue(r.bands.first { $0.startHour == 21 }!.isSmallSample)
    }

    func testPlanAtAverageAndBestBand() throws {
        let p = try XCTUnwrap(WorkPace.plan(goal: 680, trips: base, now: at(12, 21, 12), calendar: cal))
        XCTAssertEqual(p.remaining, 440, accuracy: 1e-9)
        XCTAssertEqual(p.daysLeft, 11)
        XCTAssertEqual(p.hoursAtAverage, 11, accuracy: 1e-9)      // R$ 240 em 6 h = R$ 40/h
        XCTAssertEqual(p.hoursPerDayAtAverage, 1, accuracy: 1e-9)
        XCTAssertEqual(p.best?.startHour, 17)
        XCTAssertEqual(p.hoursAtBest ?? 0, 8.8, accuracy: 1e-9)    // R$ 50/h
        XCTAssertEqual(p.fitsInBestBand, true)
        let tight = try XCTUnwrap(WorkPace.plan(goal: 2490, trips: base, now: at(12, 21, 12), calendar: cal))
        XCTAssertEqual(tight.hoursPerDayAtBest ?? 0, 2250.0 / 50 / 11, accuracy: 1e-9)
        XCTAssertEqual(tight.fitsInBestBand, false, "4,09 h por dia não cabem nas 4 h da faixa")
    }

    func testPlanDaysLeftUseLogicalToday() throws {
        // 01/01 às 03h ainda é 31/12: sobra 1 dia de dezembro.
        let lateNight = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 3))!
        let p = try XCTUnwrap(WorkPace.plan(goal: 1000, trips: base, now: lateNight, calendar: cal))
        XCTAssertEqual(p.daysLeft, 1)
        XCTAssertEqual(p.remaining, 760, accuracy: 1e-9, "dezembro ainda é o mês corrente")
        XCTAssertEqual(WorkPace.logicalDay(lateNight, calendar: cal), cal.startOfDay(for: at(12, 31, 12)))
    }

    func testPlanIsNilWithoutGoalNegativeGoalMetGoalOrHistory() {
        let now = at(12, 21, 12)
        XCTAssertNil(WorkPace.plan(goal: 0, trips: base, now: now, calendar: cal))
        XCTAssertNil(WorkPace.plan(goal: -50, trips: base, now: now, calendar: cal))
        XCTAssertNil(WorkPace.plan(goal: .nan, trips: base, now: now, calendar: cal))
        XCTAssertNil(WorkPace.plan(goal: .infinity, trips: base, now: now, calendar: cal))
        XCTAssertNil(WorkPace.plan(goal: 240, trips: base, now: now, calendar: cal), "meta batida")
        XCTAssertNil(WorkPace.plan(goal: 3000, trips: [], now: now, calendar: cal), "sem histórico")
    }

    // MARK: v2, grupos de dia lógico

    func testDayGroupFollowsLogicalDay() {
        XCTAssertEqual(WorkPace.DayGroup.of(at(12, 17, 23), calendar: cal), .monToThu)   // quinta
        XCTAssertEqual(WorkPace.DayGroup.of(at(12, 18, 10), calendar: cal), .friToSun)   // sexta
        XCTAssertEqual(WorkPace.DayGroup.of(at(12, 19, 2), calendar: cal), .friToSun)    // sábado 02h é sexta
        XCTAssertEqual(WorkPace.DayGroup.of(at(12, 21, 4, 59), calendar: cal), .friToSun) // segunda 04:59 é domingo
        XCTAssertEqual(WorkPace.DayGroup.of(at(12, 21, 5), calendar: cal), .monToThu)
        XCTAssertEqual(WorkPace.DayGroup.of(at(12, 18, 4), calendar: cal), .monToThu)    // sexta 04h é quinta
    }

    func testBandsSplitByDayGroupAndSmallSampleCannotWin() {
        // base tem sábado 19/12 e domingo 20/12. Terça 15/12 tem 15 min a R$ 40.
        let trips = base + [trip(at(12, 15, 18), 10)]
        let now = at(12, 21, 12)
        let all = WorkPace.bands(trips: trips, now: now, calendar: cal)
        let weekday = WorkPace.bands(trips: trips, now: now, calendar: cal, group: .monToThu)
        let weekend = WorkPace.bands(trips: trips, now: now, calendar: cal, group: .friToSun)
        XCTAssertEqual(all.sessions, 3)
        XCTAssertEqual(weekday.sessions, 1)
        XCTAssertEqual(weekend.sessions, 2)
        XCTAssertEqual(weekday.group, .monToThu)
        XCTAssertEqual(weekday.hours + weekend.hours, all.hours, accuracy: 1e-9)
        XCTAssertEqual(weekday.gross + weekend.gross, all.gross, accuracy: 1e-9)
        XCTAssertEqual(weekday.grossPerHour ?? 0, 40, accuracy: 1e-9)
        XCTAssertNil(weekday.best, "15 min não bastam para ser a melhor faixa")
        XCTAssertEqual(weekend.best?.startHour, 17)
        XCTAssertEqual(weekend.grossPerHour ?? 0, 40, accuracy: 1e-9)   // R$ 240 em 6 h
    }

    func testSessionStartingBeforeFiveCountsForPreviousDayGroup() {
        // Começa segunda 04:50 (domingo lógico) e passa das 05h: a sessão inteira é Sex a Dom.
        let trips = [trip(at(12, 21, 4, 50), 20), trip(at(12, 21, 5, 20), 20)]
        let now = at(12, 21, 12)
        XCTAssertEqual(WorkPace.bands(trips: trips, now: now, calendar: cal, group: .friToSun).sessions, 1)
        XCTAssertEqual(WorkPace.bands(trips: trips, now: now, calendar: cal, group: .monToThu).sessions, 0)
        XCTAssertNil(WorkPace.bands(trips: trips, now: now, calendar: cal, group: .monToThu).grossPerHour)
    }

    func testTodayReferenceUsesGroupOfLogicalToday() {
        let trips = base + [trip(at(12, 15, 18), 10)]
        let monday = WorkPace.todayReference(trips: trips, now: at(12, 21, 12), calendar: cal)
        XCTAssertEqual(monday.group, .monToThu)
        XCTAssertEqual(monday.grossPerHour ?? 0, 40, accuracy: 1e-9)
        let saturday = WorkPace.todayReference(trips: trips, now: at(12, 26, 1), calendar: cal)  // sexta lógica
        XCTAssertEqual(saturday.group, .friToSun)
        XCTAssertEqual(saturday.sessions, 2)
    }

    // MARK: v2.1, sessões agrupadas uma vez e turno de hoje

    func testClippedSessionsMatchRegroupingTripsUpToNow() {
        let trips = base + [trip(at(12, 15, 18), 10), trip(at(12, 15, 18, 40), 12), trip(at(12, 21, 4, 50), 20),
                            trip(at(12, 21, 5, 20), 20)]
        let all = WorkPace.sessions(trips)
        for t in trips.map(\.date) {
            for now in [t, t.addingTimeInterval(-60), t.addingTimeInterval(7 * 60)] {
                XCTAssertEqual(WorkPace.clipped(all, at: now), WorkPace.sessions(trips.filter { $0.date <= now }), "\(now)")
            }
        }
        let now = at(12, 21, 12)
        XCTAssertEqual(WorkPace.month(sessions: all, now: now, calendar: cal), WorkPace.month(trips: trips, now: now, calendar: cal))
        XCTAssertEqual(WorkPace.bands(sessions: all, now: now, calendar: cal, group: .friToSun),
                       WorkPace.bands(trips: trips, now: now, calendar: cal, group: .friToSun))
        let month = WorkPace.month(sessions: all, now: now, calendar: cal)
        let report = WorkPace.bands(sessions: all, now: now, calendar: cal)
        XCTAssertEqual(WorkPace.plan(goal: 900, month: month, report: report, now: now, calendar: cal),
                       WorkPace.plan(goal: 900, trips: trips, now: now, calendar: cal))
        let grouped = WorkPace.bands(sessions: all, now: now, calendar: cal, group: .monToThu)
        XCTAssertNil(WorkPace.plan(goal: 900, month: month, report: grouped, now: now, calendar: cal),
                     "o plano só aceita a janela inteira")
    }

    func testTodayFollowsLogicalDayAndReferenceExcludesIt() {
        // Domingo 20/12 tem a sessão de 17h. Segunda 21/12 03h ainda é domingo, e a viagem das 02h entra no turno.
        let trips = base + [trip(at(12, 21, 2), 25)]
        let now = at(12, 21, 3)
        let shift = WorkPace.today(sessions: WorkPace.sessions(trips), now: now, calendar: cal)
        XCTAssertEqual(shift.trips, 6)
        XCTAssertEqual(shift.gross, 175, accuracy: 1e-9)
        XCTAssertEqual(shift.hours, 3.25, accuracy: 1e-9)
        let ref = WorkPace.todayReference(trips: trips, now: now, calendar: cal)
        XCTAssertEqual(ref.group, .friToSun)
        XCTAssertEqual(ref.window.end, at(12, 20, 5), "o histórico termina no início do turno de domingo")
        XCTAssertEqual(ref.sessions, 1, "só o sábado entra, o domingo é o próprio turno")
        XCTAssertEqual(ref.best?.startHour, 10)
        XCTAssertEqual(ref.best?.grossPerHour ?? 0, 30, accuracy: 1e-9)
        let other = WorkPace.todayReference(sessions: WorkPace.sessions(trips), now: now, calendar: cal, group: .monToThu)
        XCTAssertEqual(other.sessions, 0)
        XCTAssertNil(other.grossPerHour)
    }
}
