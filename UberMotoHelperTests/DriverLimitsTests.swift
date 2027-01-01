import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Limites do motorista: desligados não mudam nada, ligados mudam só a cor e dizem por quê.
final class DriverLimitsTests: XCTestCase {

    private func offer(destination: String? = "R. Exemplo B, 1, Bangu, Rio de Janeiro") throws -> ParsedOffer {
        var o = try XCTUnwrap(OfferParser.parse(lines: OfferParserTests.realUberMotoCard))   // busca 1,1 km e 4 min, R$ 7,02
        o.destinationAddress = destination
        return o
    }

    private func analyze(_ o: ParsedOffer, _ change: (inout DriverLimits) -> Void = { _ in }) -> OfferAnalysis {
        var settings = CostSettings(costPerKm: 0.40, minRevenuePerKm: 1.20, minRevenuePerHour: 25)
        change(&settings.limits)
        return OfferCalculator.analyze(o, settings: settings)
    }

    func testEverythingOffKeepsColorAndNumbers() throws {
        let a = analyze(try offer())
        XCTAssertEqual(a.verdict, .green)
        XCTAssertTrue(a.reasons.isEmpty)
    }

    func testPickupAndFareLimitsTurnRedOnlyWhenCrossed() throws {
        let o = try offer()
        XCTAssertEqual(analyze(o) { $0.maxPickupKm = 1.1 }.verdict, .green, "igual ao limite passa")
        XCTAssertEqual(analyze(o) { $0.maxPickupKm = 1.0 }.reasons, [.longPickup])
        XCTAssertEqual(analyze(o) { $0.maxPickupKm = 1.0 }.verdict, .red)
        XCTAssertEqual(analyze(o) { $0.maxPickupMinutes = 4 }.verdict, .green)
        XCTAssertEqual(analyze(o) { $0.maxPickupMinutes = 3 }.reasons, [.longPickup])
        XCTAssertEqual(analyze(o) { $0.minFare = 7.02 }.verdict, .green)
        XCTAssertEqual(analyze(o) { $0.minFare = 7.5 }.verdict, .red)
        XCTAssertEqual(analyze(o) { $0.minFare = 7.5 }.profit, analyze(o).profit, "o limite não mexe na conta")
    }

    /// Pedido de 23/12/2026: abaixo de R$ 10 ou de R$ 1,50 por km é NÃO VALE. As cinco ofertas vistas na tela naquele dia,
    /// com a meta de 1,60 do motorista.
    func testFareOrPerKmBelowMinimumIsRed() {
        let limits = DriverLimits(minFare: 10, minPerKm: 1.5)
        let settings = CostSettings(costPerKm: 0.44, minRevenuePerKm: 1.6, minRevenuePerHour: 20, minProfitPerHour: 5, limits: limits)
        let cases: [(fare: Double, pickup: Double, trip: Double, reasons: [DriverLimits.Reason], verdict: Verdict)] = [
            (17.39, 4.7, 6.0, [], .green), (14.27, 2.7, 6.7, [], .yellow), (8.82, 3.5, 1.0, [.lowFare], .red),
            (15.82, 4.9, 5.9, [.lowPerKm], .red), (23.08, 3.4, 16.5, [.lowPerKm], .red), (7, 3, 3, [.lowFare, .lowPerKm], .red)]
        for item in cases {
            let a = OfferCalculator.analyze(ParsedOffer(fare: item.fare, pickupKm: item.pickup, tripKm: item.trip), settings: settings)
            XCTAssertEqual(a.reasons, item.reasons, "\(item)")
            XCTAssertEqual(a.verdict, item.verdict, "\(item)")
        }
    }

    /// Meta de 1,40 com mínimo de 1,50 (iPhone do dono em 28/12): nenhuma oferta sai "no limite" pelo km.
    func testGoalBelowTheMinimumPerKmHasNoEffectOnTheOffer() {
        // Com o R$/km da Uber no teto do que a tela permite, que é quando ela aprova e a nossa conta dá menos.
        func colors(goal: Double) -> Set<Verdict> {
            let settings = CostSettings(costPerKm: 0.44, minRevenuePerKm: goal, minRevenuePerHour: 20, limits: DriverLimits(minPerKm: 1.5))
            var seen: Set<Verdict> = []
            for km in [2.0, 6.8, 10, 25] {
                for perKm in stride(from: 1.0, through: 2.5, by: 0.01) {
                    var offer = ParsedOffer(fare: perKm * km, pickupKm: 1, tripKm: km - 1)
                    for shown in [nil, OfferParser.platformPerKmRange(fare: offer.fare, displayedKm: km).upperBound] {
                        offer.platformPerKm = shown
                        seen.insert(OfferCalculator.analyze(offer, settings: settings).verdict)
                    }
                }
            }
            return seen
        }
        for (goal, silent) in [(1.40, true), (1.50, false), (1.60, false)] {
            XCTAssertEqual(DriverLimits.goalHasNoEffectOnOffer(goal: goal, minPerKm: 1.5), silent, "\(goal)")
            XCTAssertEqual(colors(goal: goal).contains(.yellow), !silent, "\(goal)")
        }
        XCTAssertFalse(DriverLimits.goalHasNoEffectOnOffer(goal: 1.40, minPerKm: 0), "mínimo desligado")
    }

    func testPerKmLimitComparesWhatTheScreenShows() {
        func reasons(_ fare: Double, _ km: Double, min: Double = 1.5) -> [DriverLimits.Reason] {
            DriverLimits(minPerKm: min).reasons(for: ParsedOffer(fare: fare, pickupKm: 1, tripKm: km - 1))
        }
        XCTAssertEqual(reasons(15, 10), [], "igual ao mínimo passa")
        XCTAssertEqual(reasons(14.96, 10), [], "1,496 aparece como 1,50")
        XCTAssertEqual(reasons(14.94, 10), [.lowPerKm])
        XCTAssertEqual(reasons(1, 10, min: 0), [], "desligado")
        XCTAssertEqual(DriverLimits(minPerKm: 1.5).reasons(for: ParsedOffer(fare: 9, pickupKm: 0, tripKm: 0)), [], "sem distância não julga")
    }

    /// A Uber divide pelo km exato. O número dela decide o mínimo por km, para os dois lados. A conta não muda.
    func testPerKmLimitUsesTheNumberUberShows() throws {
        func card(_ fare: String, _ perKm: String?, _ pickup: String, _ trip: String) throws -> ParsedOffer {
            let lines = ["Moto", "R$ \(fare)"] + (perKm.map { ["Est. de R$\($0)/km"] } ?? [])
                + ["4 min • \(pickup) km", "R. Exemplo A, 1, Bangu", "9 minutos • \(trip) km", "R. Exemplo B, 2, Bangu", "Aceitar"]
            return try XCTUnwrap(OfferParser.parse(lines: lines), "\(lines)")
        }
        let settings = CostSettings(costPerKm: 0.44, minRevenuePerKm: 1.6, minRevenuePerHour: 20, limits: DriverLimits(minPerKm: 1.5))
        let same = OfferCalculator.analyze(try card("10,07", "1,50", "1.4", "5.4"), settings: settings)
        XCTAssertEqual(same.offer.platformPerKm, 1.50)
        XCTAssertEqual(same.reasons, [], "1,48 na nossa conta, 1,50 na tela da Uber")
        XCTAssertEqual(same.verdict, .yellow, "a meta de 1,60 continua valendo")
        XCTAssertEqual(same.revenuePerKm, 10.07 / 6.8, accuracy: 0.0001, "a conta não muda")

        let below = OfferCalculator.analyze(try card("10,07", "1,49", "1.4", "5.4"), settings: settings)
        XCTAssertEqual(below.reasons, [.lowPerKm])
        XCTAssertEqual(below.verdict, .red)
        // 1,50 na nossa conta e 1,49 na tela da Uber: vale o dela.
        XCTAssertEqual(OfferCalculator.analyze(try card("10,20", "1,49", "1.4", "5.4"), settings: settings).reasons, [.lowPerKm])
        // Sem o número da Uber, vale a nossa conta.
        XCTAssertEqual(OfferCalculator.analyze(try card("10,07", nil, "1.4", "5.4"), settings: settings).reasons, [.lowPerKm])
    }

    func testUnknownPickupIsNotJudged() throws {
        var o = try offer()
        o.pickupUnknown = true
        o.pickupMin = nil
        XCTAssertTrue(analyze(o) { $0.maxPickupKm = 0.5; $0.maxPickupMinutes = 1 }.reasons.isEmpty)
    }

    func testLowRatingTakesGreenAwayAndUnreadRatingChangesNothing() throws {
        var o = try offer()
        XCTAssertEqual(o.passengerRating, 4.89)
        XCTAssertEqual(analyze(o) { $0.minPassengerRating = 4.89 }.verdict, .green)
        XCTAssertEqual(analyze(o) { $0.minPassengerRating = 4.9 }.verdict, .yellow)
        XCTAssertEqual(analyze(o) { $0.minPassengerRating = 4.9 }.reasons, [.lowRating])
        o.passengerRating = nil
        XCTAssertEqual(analyze(o) { $0.minPassengerRating = 5 }.verdict, .green)
    }

    func testBairroLists() throws {
        let o = try offer()
        XCTAssertEqual(analyze(o) { $0.avoidedBairros = ["Bangu"] }.verdict, .yellow)
        XCTAssertEqual(analyze(o) { $0.avoidedBairros = ["BANGÚ"] }.reasons, [.avoidedDestination], "acento e caixa não importam")
        XCTAssertTrue(analyze(o) { $0.avoidedBairros = ["Realengo"] }.reasons.isEmpty)
        XCTAssertEqual(analyze(o) { $0.preferredBairros = ["Bangu"] }.reasons, [.preferredDestination])
        XCTAssertEqual(analyze(o) { $0.preferredBairros = ["Bangu"] }.verdict, .green)
        XCTAssertEqual(analyze(o) { $0.avoidedBairros = ["Bangu"]; $0.preferredBairros = ["Bangu"] }.reasons, [.avoidedDestination])
        // Rua com o nome do bairro não é o bairro.
        XCTAssertTrue(analyze(try offer(destination: "Rua Bangu, 10, Centro, Rio de Janeiro")) { $0.avoidedBairros = ["Bangu"] }.reasons.isEmpty)
        XCTAssertTrue(analyze(try offer(destination: nil)) { $0.avoidedBairros = ["Bangu"] }.reasons.isEmpty)
    }

    /// Duas Freguesias: sem dizer qual, vale para as duas. Dizendo, não confunde uma com a outra.
    func testBairroWithTwoPlaces() {
        XCTAssertEqual(DriverLimits.officialBairro("freguesia"), "Freguesia")
        XCTAssertEqual(DriverLimits.officialBairro("Freguesia (ilha)"), "Freguesia (Ilha)")
        XCTAssertEqual(DriverLimits.officialBairro("bangu"), "Bangu")
        XCTAssertNil(DriverLimits.officialBairro("Bangú do Norte"))
        XCTAssertNil(DriverLimits.officialBairro("  "))
        XCTAssertTrue(DriverLimits.sameBairro("Freguesia", "Freguesia (Jacarepaguá)"))
        XCTAssertTrue(DriverLimits.sameBairro("Freguesia (Ilha)", "FREGUESIA"))
        XCTAssertFalse(DriverLimits.sameBairro("Freguesia (Ilha)", "Freguesia (Jacarepaguá)"))
        XCTAssertFalse(DriverLimits.sameBairro("Penha", "Penha Circular"))
    }

    /// Limite não melhora oferta ruim.
    func testLimitNeverImprovesTheColor() {
        XCTAssertEqual(DriverLimits.apply([.preferredDestination], to: .red), .red)
        XCTAssertEqual(DriverLimits.apply([.lowRating], to: .red), .red)
        XCTAssertEqual(DriverLimits.apply([.lowRating, .lowFare], to: .green), .red)
        XCTAssertEqual(DriverLimits.apply([], to: .yellow), .yellow)
    }

    /// A cor com a volta não pode ficar melhor que o limite permite.
    func testReturnTripRespectsTheLimit() throws {
        var settings = CostSettings(costPerKm: 0.40, minRevenuePerKm: 1.20, minRevenuePerHour: 25)
        settings.limits.minFare = 50
        let a = OfferCalculator.analyze(try offer(), settings: settings)
        XCTAssertEqual(ReturnTrip.evaluate(a, returnKm: 0, returnMinutes: 0, settings: settings).verdict, .red)
    }

    func testReasonTextIsOwnLineWithoutDigits() {
        for reason in DriverLimits.Reason.allCases {
            XCTAssertTrue(OfferParser.isOwnLine(reason.label), reason.label)
            XCTAssertFalse(reason.label.contains(where: \.isNumber), reason.label)
        }
    }

    // MARK: Nota do passageiro

    func testRatingFormats() {
        func rating(_ line: String) -> Double? { OfferParser.rating(in: ["R$ 7,02", line], after: 0) }
        XCTAssertEqual(rating("4,89 (1478)"), 4.89)
        XCTAssertEqual(rating("4,89 (1478"), 4.89)
        XCTAssertEqual(rating("* 4,83 (473)"), 4.83)
        XCTAssertEqual(rating("★ 5,0"), 5.0)
        XCTAssertEqual(rating("4.92"), 4.92)
        for other in ["14:11", "4 min • 1.1 km", "5,4", "100", "5,99 (10)", "Rua 4,89", "R$ 4,89", "14,89"] {
            XCTAssertNil(rating(other), other)
        }
        XCTAssertNil(OfferParser.rating(in: ["4,89 (1478)", "R$ 7,02"], after: 1), "acima da tarifa não é deste cartão")
    }

    // MARK: Revisão e turno

    func testMaintenanceOnlySpeaksWhenClose() {
        let shifts = [WorkShift(start: .distantPast, end: .now, initialKm: 4_000, finalKm: 4_150, costPerKm: 0.4),
                      WorkShift(start: .now, initialKm: 4_300, costPerKm: 0.4)]
        XCTAssertEqual(MaintenanceReminder.odometer(shifts), 4_300)
        XCTAssertNil(MaintenanceReminder.odometer([WorkShift(start: .now, costPerKm: 0.4)]))
        XCTAssertNil(MaintenanceReminder.message(next: 0, odometer: 4_300), "revisão não preenchida")
        XCTAssertNil(MaintenanceReminder.message(next: 5_000, odometer: nil))
        XCTAssertNil(MaintenanceReminder.message(next: 4_601, odometer: 4_300))
        XCTAssertEqual(MaintenanceReminder.message(next: 4_600, odometer: 4_300), "Faltam 300 km para a revisão da NMAX.")
        XCTAssertEqual(MaintenanceReminder.message(next: 4_250, odometer: 4_300), "Revisão da NMAX vencida há 50 km.")
    }

    func testShiftChangeTellsOpeningClosingAndCorrectionApart() {
        let active = WorkShift(start: .now, costPerKm: 0.4)
        var closed = active
        closed.end = .now
        XCTAssertEqual(ShiftChange(before: [], saved: active), .opened)
        XCTAssertEqual(ShiftChange(before: [active], saved: closed), .closed)
        XCTAssertNil(ShiftChange(before: [closed], saved: closed), "corrigir turno antigo não desliga a captura")
        XCTAssertNil(ShiftChange(before: [], saved: closed), "registrar turno antigo também não")
        XCTAssertNil(ShiftChange(before: [active], saved: active))
    }

    // MARK: Campos do parser, de uma vez

    /// Todos os campos de cada cartão real, numa linha. Mudança em qualquer campo aparece aqui, inclusive nos que
    /// nenhum outro teste olha.
    func testParserGolden() {
        func line(_ raw: [String]) -> String {
            guard let o = OfferParser.parse(lines: raw) else { return "nada" }
            func n(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "-" }
            return [n(o.fare), n(o.pickupKm), n(o.tripKm), n(o.pickupMin), n(o.tripMin), n(o.platformPerKm),
                    n(o.passengerRating), o.pickupUnknown ? "total" : "pernas", o.isFoodDelivery ? "food" : "moto",
                    o.pickupAddress ?? "-", o.destinationAddress ?? "-"].joined(separator: " | ")
        }
        XCTAssertEqual(line(OfferParserTests.realUberMotoCard),
                       "7.02 | 1.10 | 3.20 | 4.00 | 9.00 | 1.63 | 4.89 | pernas | moto | "
                       + "Rua Exemplo A, Bairro, Rio de Janeiro | R. Exemplo B, 1, Bairro, Rio de Janeiro")
        XCTAssertEqual(line(OfferParserTests.realUberMotoCard2),
                       "10.07 | 1.60 | 5.40 | 5.00 | 12.00 | 1.44 | 4.83 | pernas | moto | "
                       + "R. Exemplo F, Bairro, Rio de Janeiro | Rua Exemplo E, 274, Bairro E, Rio de Janeiro")
        XCTAssertEqual(line(OfferParserTests.realTransitionFrame), "nada")
        XCTAssertTrue(line(OfferParserTests.realNinetyNineFoodCard).hasPrefix("9.09 | 0.00 | 5.80 | - | - | - | - | total | food | "))
    }
}
