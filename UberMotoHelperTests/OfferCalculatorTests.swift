import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

final class OfferCalculatorTests: XCTestCase {
    let settings = CostSettings(costPerKm: 0.40, minRevenuePerKm: 1.20, minRevenuePerHour: 25)

    // Conta feita à mão: total 7,5 km; custo busca 1,2×0,40 = 0,48; custo total 3,00;
    // R$/km 12,50/7,5 = 1,6667; lucro 9,50; 19 min -> 12,50/(19/60) = 39,47/h.
    func testUberExample() {
        let offer = ParsedOffer(fare: 12.50, pickupKm: 1.2, tripKm: 6.3, pickupMin: 4, tripMin: 15)
        let a = OfferCalculator.analyze(offer, settings: settings)
        XCTAssertEqual(a.pickupCost, 0.48, accuracy: 0.0001)
        XCTAssertEqual(a.totalKm, 7.5, accuracy: 0.0001)
        XCTAssertEqual(a.revenuePerKm, 1.6667, accuracy: 0.0001)
        XCTAssertEqual(a.profit, 9.50, accuracy: 0.0001)
        XCTAssertEqual(a.grossPerHour ?? 0, 39.4737, accuracy: 0.001)
        XCTAssertEqual(a.paidDistanceShare, 0.84, accuracy: 0.0001)
        XCTAssertEqual(a.verdict, .green)
    }

    // Deadhead longo derruba a corrida: 4 km de busca para 3 km de viagem a R$ 6,00 -> 0,857/km (71% da meta).
    func testLongPickupTurnsRed() {
        let offer = ParsedOffer(fare: 6.00, pickupKm: 4.0, tripKm: 3.0, pickupMin: 10, tripMin: 8)
        let a = OfferCalculator.analyze(offer, settings: settings)
        XCTAssertEqual(a.pickupCost, 1.60, accuracy: 0.0001)
        XCTAssertEqual(a.verdict, .red)
    }

    // 1,05/km = 87,5% da meta -> amarelo.
    func testYellowBand() {
        let offer = ParsedOffer(fare: 10.50, pickupKm: 2.0, tripKm: 8.0, pickupMin: nil, tripMin: nil)
        let a = OfferCalculator.analyze(offer, settings: settings)
        XCTAssertNil(a.grossPerHour)
        XCTAssertEqual(a.verdict, .yellow)
    }

    // Cartão real de 07/12: R$ 7,02, busca 1,1 km/4 min, viagem 3,2 km/9 min.
    // Busca 0,44; km total 4,3; R$/km 1,6326 (a Uber mostra 1,63); lucro 7,02 − 1,72 = 5,30; 13 min -> 32,40/h.
    func testRealUberMotoCard() {
        let offer = ParsedOffer(fare: 7.02, pickupKm: 1.1, tripKm: 3.2, pickupMin: 4, tripMin: 9)
        let a = OfferCalculator.analyze(offer, settings: settings)
        XCTAssertEqual(a.pickupCost, 0.44, accuracy: 0.0001)
        XCTAssertEqual(a.revenuePerKm, 1.6326, accuracy: 0.0001)
        XCTAssertEqual(a.profit, 5.30, accuracy: 0.0001)
        XCTAssertEqual(a.grossPerHour ?? 0, 32.4, accuracy: 0.001)
        XCTAssertEqual(a.verdict, .green)
    }

    // Cartão real da 99 Entrega: R$ 9,09, só "Distância total 5,8 km", sem tempo.
    // Custo 5,8×0,40 = 2,32; lucro 6,77; R$/km 9,09/5,8 = 1,5672 (≥ 1,20) -> verde. Sem R$/h.
    func testRealNinetyNineFoodCard() {
        let offer = ParsedOffer(fare: 9.09, pickupKm: 0, tripKm: 5.8, pickupMin: nil, tripMin: nil,
                                pickupUnknown: true)
        let a = OfferCalculator.analyze(offer, settings: settings)
        XCTAssertEqual(a.totalCost, 2.32, accuracy: 0.0001)
        XCTAssertEqual(a.profit, 6.77, accuracy: 0.0001)
        XCTAssertEqual(a.revenuePerKm, 1.5672, accuracy: 0.0001)
        XCTAssertNil(a.grossPerHour)
        XCTAssertEqual(a.verdict, .green)
    }

    func testNetFloorAndMissingTime() {
        var config = settings
        config.minProfitPerHour = 30
        let offer = ParsedOffer(fare: 15, pickupKm: 2, tripKm: 10, pickupMin: 5, tripMin: 20)
        let a = OfferCalculator.analyze(offer, settings: config)
        XCTAssertEqual(a.profitPerHour ?? 0, 24.48, accuracy: 0.001)
        XCTAssertEqual(a.verdict, .yellow)
        XCTAssertEqual(OfferCalculator.analyze(offer, settings: settings).verdict, .green)
        XCTAssertEqual(ReturnTrip.evaluate(a, returnKm: 1, returnMinutes: 4, settings: config).verdict, .red)
        let food = ParsedOffer(fare: 9.09, pickupKm: 0, tripKm: 5.8, pickupMin: nil, tripMin: nil, pickupUnknown: true)
        let partial = OfferCalculator.analyze(food, settings: config)
        XCTAssertNil(partial.profitPerHour)
        XCTAssertEqual(partial.verdict, .green)
        XCTAssertTrue(OfferParser.isOwnLine("Parcial por km"))
        XCTAssertTrue(OfferParser.isOwnLine("Líquido/h 24,48"))
    }

    func testCostBreakdown() throws {
        let cost = try XCTUnwrap(MotoCost.calculate(gas: 6, efficiency: 30, km: 10000, wear: [600, 400], fixed: [500]))
        XCTAssertEqual(cost.variable, 0.30, accuracy: 0.0001)
        XCTAssertEqual(cost.full, 0.35, accuracy: 0.0001)
        XCTAssertNil(MotoCost.calculate(gas: 6, efficiency: 0, km: 10000, wear: [], fixed: []))
        XCTAssertNil(MotoCost.calculate(gas: 6, efficiency: 30, km: 0, wear: [], fixed: []))
    }

    func testFoodMedianNeedsRecentComparableDeliveries() throws {
        let samples = [12, 20, 17, 70, 19, 25].map { FoodTiming(km: 5, minutes: Double($0)) }
        XCTAssertNil(FoodTiming.median(km: 5, samples: Array(samples.prefix(4))))
        XCTAssertNil(FoodTiming.median(km: 9, samples: samples))
        XCTAssertNil(FoodTiming.median(km: 5, samples: samples, now: Date.now.addingTimeInterval(31 * 86400)))
        XCTAssertEqual(try XCTUnwrap(FoodTiming.median(km: 5, samples: samples)).minutes, 19.5)
        XCTAssertTrue(OfferParser.isOwnLine("Mediana Food 20 minutos em 6 entregas"))
    }

    func testLossIsRed() {
        let offer = ParsedOffer(fare: 2.00, pickupKm: 3.0, tripKm: 3.0, pickupMin: 5, tripMin: 5)
        XCTAssertEqual(OfferCalculator.analyze(offer, settings: settings).verdict, .red)
    }
}
