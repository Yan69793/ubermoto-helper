import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Textos TRANSCRITOS de 5 prints reais do Uber Driver (11/12/2026), com ruas trocadas por genéricas e bairros
/// mantidos. Não é saída do Vision: a divisão em linhas imita o `TripParser.rows`. Mesmos casos de
/// `ferramentas/porte_importacao.py`.
final class TripParserTests: XCTestCase {

    private let tela1 = [
        "22:19", "Histórico de ganhos", "Tipo Recurso 07/12 - 13/12 Ap",
        "Duque de Caxias", "BR-493 Rio de Janeiro 106",
        "Avenida Exemplo A, Santo Cristo - Rio de", "Janeiro - RJ, 20000-001, Brasil",
        "R. Exemplo B, Botafogo - Rio de Janeiro - RJ,", "20000-002, Brasil",
        "R$ 23,65 Aumentou 18:37", "Moto · 15 min 51 segundos · 9.60 km", "R$ 4,00 Preço dinâmico",
        "Duque de Caxias", "BR-493 Rio de Janeiro 106",
        "Avenida Exemplo C, Lagoa - Rio de Janeiro - RJ,", "20000-003, Brasil",
        "Imperial Exemplo - Rio de Janeiro - RJ,", "20000-004, Brasil",
        "qui., 10 de dez.", "Página inicial Descubra Ganhos Mensagens Menu",
    ]
    private let tela2 = [
        "22:19", "Histórico de ganhos", "20000-005, Brasil",
        "Rua Exemplo D, Santa Teresa - Rio de", "Janeiro - RJ, 20000-006, Brasil",
        "R$ 9,55 19:36", "Moto · 11 min 38 segundos · 4.01 km", "R$ 4,00", "Preço dinâmico",
        "Méier Rio de Janeiro", "Anil Botafogo",
        "Largo Exemplo, Humaitá - Rio de Janeiro - RJ,", "20000-007, Brasil",
        "Rua Exemplo E, Flamengo - Rio de Janeiro", "- RJ, 20000-008, Brasil",
        "R$ 24,85 19:02", "Moto · 19 min 8 segundos · 9.93 km", "R$ 7,50 Preço dinâmico",
        "Duque de Caxias", "BR-493 Rio de Janeiro 106",
    ]
    private let tela3 = [
        "22:19", "R$ 9,79 20:05", "Moto Prioridade · 4 min 25 segundos · 1.89 km", "R$ 3,00 Preço dinâmico",
        "Méier Rio de Janeiro", "Tijuca", "Anil Botafogo",
        "Rua Exemplo F, Glória - Rio de Janeiro - RJ, 20000-009,", "Brasil",
        "Rua Exemplo G, Laranjeiras - Rio de Janeiro - RJ,", "20000-010, Brasil",
        "R$ 13,45 19:41", "Moto · 10 min 10 segundos · 3.60 km", "R$ 6,00 Preço dinâmico",
        "Madureira", "Méier Rio de Janeiro 104", "Anil Botafogo",
        "Rua Exemplo H, Laranjeiras - Rio de Janeiro - RJ,", "20000-011, Brasil",
    ]
    private let tela4 = [
        "22:19", "Pl. Exemplo, Flamengo - Rio de Janeiro - RJ,", "20000-012, Brasil",
        "Pç. Exemplo, Laranjeiras - Rio de Janeiro - RJ,", "20000-013, Brasil",
        "R$ 9,25", "20:11", "Moto · 4 min 36 segundos · 1.96 km", "R$ 4,00 Preço dinâmico",
        "Aeroporto Santos Dumont (SDU)", "Tijuca Flamengo", "Urca", "Botafogo",
        "Rua Exemplo I, Laranjeiras - Rio de Janeiro - RJ,", "20000-014, Brasil",
        "Rua Exemplo E, Flamengo - Rio de Janeiro", "- RJ, 20000-015, Brasil",
        "R$ 0,00 20:06", "Moto · Cancelado pelo usuário", "Educacional Miraflores",
    ]
    private let detalhe = [
        "22:18", "Detalhes da viagem", "Moto · 11 de dez. de 2026 · 20:15", "R$ 12,29", "Preço antecipado: R$ 12,29",
        "Fleming Park", "Maternidade Escola da Ufrj", "CTI - CAsa De Saude Exemplo",
        "Duração Distância", "3 min 38 segundos 1.50 km",
        "Pr. Exemplo, Flamengo - Rio de Janeiro -", "RJ, 20000-016, Brasil",
        "Pç. Exemplo, Laranjeiras - Rio de Janeiro -", "RJ, 20000-017, Brasil",
        "Pontos ganhos: 2 pontos",
    ]

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    // MARK: Lista

    func testListSkipsCutCardAndReadsFullCard() throws {
        let r = TripParser.parse(lines: tela1)
        XCTAssertEqual(r.trips.count, 1)
        let t = try XCTUnwrap(r.trips.first)
        XCTAssertEqual(t.fare, 23.65, accuracy: 0.001)
        XCTAssertEqual(t.hour, 18); XCTAssertEqual(t.minute, 37)
        XCTAssertEqual(t.durationSec, 951)
        XCTAssertEqual(try XCTUnwrap(t.km), 9.60, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(t.surge), 4.00, accuracy: 0.001)
        XCTAssertEqual(t.vehicle, "Moto")
        XCTAssertEqual(t.originBairro, "Lagoa")
        XCTAssertNil(t.destinationBairro, "nome de lugar sem rua não tem bairro separado")
        XCTAssertNil(t.day, "cabeçalho abaixo do cartão vale para os cartões de baixo")
    }

    func testSplitSurgeAndCardCutAtBottom() throws {
        let r = TripParser.parse(lines: tela2)
        XCTAssertEqual(r.trips.count, 2)
        let a = r.trips[0], b = r.trips[1]
        XCTAssertEqual(a.fare, 9.55, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(a.surge), 4.00, accuracy: 0.001)
        XCTAssertEqual(a.durationSec, 698)
        XCTAssertEqual(a.originBairro, "Humaitá")
        XCTAssertEqual(a.destinationBairro, "Flamengo")
        XCTAssertEqual(b.fare, 24.85, accuracy: 0.001)
        XCTAssertEqual(b.hour, 19); XCTAssertEqual(b.minute, 2)
        XCTAssertEqual(b.durationSec, 1148)
        XCTAssertEqual(try XCTUnwrap(b.surge), 7.50, accuracy: 0.001)
        XCTAssertNil(b.originBairro)
    }

    func testVehicleAndLoneBrasilLine() throws {
        let r = TripParser.parse(lines: tela3)
        XCTAssertEqual(r.trips.count, 2)
        XCTAssertEqual(r.trips[0].vehicle, "Moto Prioridade")
        XCTAssertEqual(r.trips[0].durationSec, 265)
        XCTAssertEqual(r.trips[0].originBairro, "Glória")
        XCTAssertEqual(r.trips[0].destinationBairro, "Laranjeiras")
        XCTAssertEqual(r.trips[1].originBairro, "Laranjeiras")
        XCTAssertNil(r.trips[1].destinationBairro)
    }

    func testTimeOnOwnLineAndCancelledCard() throws {
        let r = TripParser.parse(lines: tela4)
        XCTAssertEqual(r.trips.count, 1)
        XCTAssertEqual(r.cancelled, 1)
        let t = try XCTUnwrap(r.trips.first)
        XCTAssertEqual(t.fare, 9.25, accuracy: 0.001)
        XCTAssertEqual(t.hour, 20); XCTAssertEqual(t.minute, 11)
        XCTAssertEqual(t.originBairro, "Laranjeiras")
        XCTAssertEqual(t.destinationBairro, "Flamengo")
    }

    func testHeaderAppliesBelowAndStrayTimeGoesToNextCard() throws {
        let lines = ["sex., 11 de dez.", "R$ 10,00 21:00", "Moto · 5 min · 2.00 km",
                     "Rua Exemplo, Centro - Rio de Janeiro - RJ, 20000-018, Brasil",
                     "21:30", "R$ 8,00", "Moto · 1 h 2 min · 3,5 km"]
        let r = TripParser.parse(lines: lines)
        XCTAssertEqual(r.trips.count, 2)
        XCTAssertEqual(r.trips.map(\.day), [TripDay(year: nil, month: 12, day: 11, weekday: 6),
                                            TripDay(year: nil, month: 12, day: 11, weekday: 6)])
        XCTAssertEqual(r.trips[0].hour, 21); XCTAssertEqual(r.trips[0].minute, 0)
        XCTAssertEqual(r.trips[1].hour, 21); XCTAssertEqual(r.trips[1].minute, 30)
        XCTAssertEqual(r.trips[1].durationSec, 3_720)
        XCTAssertEqual(try XCTUnwrap(r.trips[1].km), 3.5, accuracy: 0.001)
    }

    func testStatusBarClockIsNotTripTime() {
        let r = TripParser.parse(lines: ["22:19", "R$ 9,00", "Moto · 3 min · 1.00 km"])
        XCTAssertTrue(r.trips.isEmpty)
        XCTAssertEqual(r.unreadable, 1)
    }

    func testPeriodTotalIsNotATrip() {
        XCTAssertTrue(TripParser.parse(lines: ["R$ 1.234,56", "Ganhos da semana"]).trips.isEmpty)
    }

    // MARK: Detalhe

    func testDetailScreen() throws {
        let r = TripParser.parse(lines: detalhe)
        XCTAssertTrue(r.isDetail)
        let t = try XCTUnwrap(r.trips.first)
        XCTAssertEqual(t.fare, 12.29, accuracy: 0.001)
        XCTAssertEqual(t.durationSec, 218)
        XCTAssertEqual(try XCTUnwrap(t.km), 1.50, accuracy: 0.001)
        XCTAssertEqual(t.day, TripDay(year: 2026, month: 12, day: 11, weekday: nil))
        XCTAssertEqual(t.hour, 20); XCTAssertEqual(t.minute, 15)
        XCTAssertEqual(t.originBairro, "Flamengo")
        XCTAssertEqual(t.destinationBairro, "Laranjeiras")
        XCTAssertNil(t.surge)
    }

    // MARK: Linhas

    func testRowsMergeSameHeightLeftToRight() {
        let boxes = [OCRBox(text: "18:37", x: 0.9, y: 0.497, height: 0.012),
                     OCRBox(text: "R$ 23,65", x: 0.15, y: 0.498, height: 0.018),
                     OCRBox(text: "Aumentou", x: 0.4, y: 0.497, height: 0.012),
                     OCRBox(text: "Moto · 15 min", x: 0.15, y: 0.52, height: 0.012)]
        XCTAssertEqual(TripParser.rows(from: boxes), ["R$ 23,65 Aumentou 18:37", "Moto · 15 min"])
    }

    // MARK: Data

    func testYearFromWeekday() throws {
        var t = ParsedTrip(fare: 10, hour: 18, minute: 0)
        t.day = TripDay(year: nil, month: 12, day: 10, weekday: 5)        // quinta
        let r = TripParser.resolve([t], fallbackDay: Date(), reference: date(2026, 12, 11, 22, 20), calendar: calendar)
        XCTAssertEqual(r.trips.first?.date, date(2026, 12, 10, 18, 0))
        XCTAssertEqual(r.trips.first?.assumedDay, false)
    }

    func testWrongWeekdayIsUnresolved() {
        var t = ParsedTrip(fare: 10, hour: 18, minute: 0)
        t.day = TripDay(year: nil, month: 12, day: 10, weekday: 2)
        let r = TripParser.resolve([t], fallbackDay: Date(), reference: date(2026, 12, 11, 22, 20), calendar: calendar)
        XCTAssertTrue(r.trips.isEmpty)
        XCTAssertEqual(r.unresolved, 1)
    }

    func testFutureDateWithoutYearGoesToPreviousYear() {
        var t = ParsedTrip(fare: 10, hour: 18, minute: 0)
        t.day = TripDay(year: nil, month: 12, day: 25, weekday: nil)
        let r = TripParser.resolve([t], fallbackDay: Date(), reference: date(2026, 12, 11, 22, 20), calendar: calendar)
        XCTAssertEqual(r.trips.first?.date, date(2025, 12, 25, 18, 0))
    }

    func testInvalidDayIsUnresolved() {
        var t = ParsedTrip(fare: 10, hour: 18, minute: 0)
        t.day = TripDay(year: 2026, month: 11, day: 31, weekday: nil)
        let r = TripParser.resolve([t], fallbackDay: Date(), reference: date(2026, 12, 11, 22, 20), calendar: calendar)
        XCTAssertEqual(r.unresolved, 1)
    }

    func testFallbackDayAndMergeOfRepeatedTrip() throws {
        let list = TripParser.parse(lines: tela2).trips[0]                 // sem dia, com bairros
        var bare = ParsedTrip(fare: 9.55, hour: 19, minute: 36)            // mesma viagem lida sem endereço
        bare.km = 4.01
        let r = TripParser.resolve([bare, list], fallbackDay: date(2026, 12, 11, 0, 0),
                                   reference: date(2026, 12, 11, 22, 20), calendar: calendar)
        XCTAssertEqual(r.trips.count, 1)
        let t = try XCTUnwrap(r.trips.first)
        XCTAssertEqual(t.date, date(2026, 12, 11, 19, 36))
        XCTAssertTrue(t.assumedDay)
        XCTAssertEqual(t.trip.originBairro, "Humaitá")
        XCTAssertEqual(t.trip.durationSec, 698)
    }

    func testDaylessCardInheritsDayFromSameCardInAnotherPrint() throws {
        var dated = ParsedTrip(fare: 9.55, hour: 19, minute: 36)
        dated.day = TripDay(year: nil, month: 12, day: 10, weekday: 5)
        let dayless = ParsedTrip(fare: 9.55, hour: 19, minute: 36)
        let r = TripParser.resolve([dayless, dated], fallbackDay: date(2026, 12, 11, 0, 0),
                                   reference: date(2026, 12, 11, 22, 20), calendar: calendar)
        XCTAssertEqual(r.trips.count, 1)
        XCTAssertEqual(r.trips.first?.date, date(2026, 12, 10, 19, 36))
        XCTAssertEqual(r.trips.first?.assumedDay, false)
    }

    // O "Histórico de ganhos" do Uber Driver põe as viagens de 0:00 a 3:59 sob o cabeçalho do dia anterior
    // (print de 12/12/2026 06:29: 0:48 sob "sex., 11 de dez."; o portal registra sáb. 12/12 00:48).
    func testListHeaderAfterMidnightIsNextCalendarDay() throws {
        let r = TripParser.parse(lines: ["sex., 11 de dez.", "R$ 24,64 0:48", "Moto · 19 min 12 segundos · 11.68 km"])
        let resolved = TripParser.resolve(r.trips, fallbackDay: date(2026, 12, 12, 0, 0),
                                          reference: date(2026, 12, 12, 6, 30), calendar: calendar)
        let t = try XCTUnwrap(resolved.trips.first)
        XCTAssertEqual(t.date, date(2026, 12, 12, 0, 48))
        XCTAssertFalse(t.assumedDay)
    }

    func testListHeaderCutAtFourInTheMorning() {
        var early = ParsedTrip(fare: 10, hour: 3, minute: 59)
        early.day = TripDay(year: nil, month: 12, day: 11, weekday: 6)
        var four = ParsedTrip(fare: 11, hour: 4, minute: 0)
        four.day = TripDay(year: nil, month: 12, day: 11, weekday: 6)
        let r = TripParser.resolve([early, four], fallbackDay: Date(), reference: date(2026, 12, 12, 6, 30), calendar: calendar)
        XCTAssertEqual(r.trips.map(\.date), [date(2026, 12, 12, 3, 59), date(2026, 12, 11, 4, 0)])
    }

    func testListHeaderAfterMidnightAcrossYearEnd() {
        var t = ParsedTrip(fare: 10, hour: 0, minute: 30)
        t.day = TripDay(year: nil, month: 12, day: 31, weekday: 5)        // qui., 31/12/2026
        let r = TripParser.resolve([t], fallbackDay: Date(), reference: date(2027, 1, 1, 6, 0), calendar: calendar)
        XCTAssertEqual(r.trips.first?.date, date(2027, 1, 1, 0, 30))
    }

    func testDaylessCardInheritingListHeaderAfterMidnightIsNextDay() {
        var dated = ParsedTrip(fare: 24.64, hour: 0, minute: 48)
        dated.day = TripDay(year: nil, month: 12, day: 11, weekday: 6)
        let dayless = ParsedTrip(fare: 24.64, hour: 0, minute: 48)
        let r = TripParser.resolve([dayless, dated], fallbackDay: date(2026, 12, 12, 0, 0),
                                   reference: date(2026, 12, 12, 6, 30), calendar: calendar)
        XCTAssertEqual(r.trips.count, 1)
        XCTAssertEqual(r.trips.first?.date, date(2026, 12, 12, 0, 48))
    }

    func testDetailAndChosenDayAfterMidnightAreNotShifted() {
        var detail = ParsedTrip(fare: 24.64, hour: 0, minute: 48)
        detail.day = TripDay(year: 2026, month: 12, day: 12, weekday: nil)
        let chosen = ParsedTrip(fare: 22.10, hour: 0, minute: 15)
        let r = TripParser.resolve([detail, chosen], fallbackDay: date(2026, 12, 12, 0, 0),
                                   reference: date(2026, 12, 12, 6, 30), calendar: calendar)
        XCTAssertEqual(r.trips.map(\.date), [date(2026, 12, 12, 0, 48), date(2026, 12, 12, 0, 15)])
    }

    func testHeaderWithDayTotalOnSameLine() {
        let r = TripParser.parse(lines: ["qui., 10 de dez. R$ 245,30", "R$ 10,00 21:00", "Moto · 5 min · 2.00 km"])
        XCTAssertEqual(r.trips.first?.day, TripDay(year: nil, month: 12, day: 10, weekday: 5))
    }

    func testHouseNumberIsNotBairro() {
        let lines = ["R. Exemplo, 120 - Copacabana, Rio de Janeiro - RJ, 20000-019, Brasil",
                     "Shopping Exemplo, R. Exemplo, 116 - Botafogo, Rio de Janeiro - RJ, 20000-020, Brasil"]
        XCTAssertEqual(TripParser.addressBairros(in: lines), ["Copacabana", "Botafogo"])
    }

    // MARK: Resumo

    func testSummaryCountsOnlyReadKmAndTime() throws {
        let trips = [TripFigure(date: date(2026, 12, 11, 20, 0), fare: 10, km: 2, durationSec: 600, surge: 2),
                     TripFigure(date: date(2026, 12, 11, 21, 0), fare: 20, km: nil, durationSec: nil, surge: nil),
                     TripFigure(date: date(2026, 12, 10, 18, 0), fare: 12, km: 4, durationSec: 1_200, surge: nil)]
        let s = TripParser.summary(trips, calendar: calendar)
        XCTAssertEqual(s.count, 3)
        XCTAssertEqual(s.gross, 42, accuracy: 0.001)
        XCTAssertEqual(s.kmTotal, 6, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(s.revenuePerKm), 22.0 / 6, accuracy: 0.001)
        XCTAssertEqual(s.paidHours, 0.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(s.grossPerPaidHour), 44, accuracy: 0.001)
        XCTAssertEqual(s.surgeTotal, 2, accuracy: 0.001)
        XCTAssertEqual(s.days, 2)
        let days = TripParser.byDay(trips, calendar: calendar)
        XCTAssertEqual(days.map(\.count), [2, 1])
        XCTAssertEqual(days.first?.gross ?? 0, 30, accuracy: 0.001)
    }
}
