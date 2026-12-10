import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Volta vazia até casa entrando na conta da oferta (pedido de 08/12).
final class ReturnTripTests: XCTestCase {

    private let settings = CostSettings(costPerKm: 0.40, minRevenuePerKm: 1.20, minRevenuePerHour: 25)

    /// Oferta do print de 08/12: R$ 9,81, busca 1,7 km em 4 min, corrida 5,5 km em 12 min.
    private func offer() -> OfferAnalysis {
        OfferCalculator.analyze(ParsedOffer(fare: 9.81, pickupKm: 1.7, tripKm: 5.5, pickupMin: 4, tripMin: 12),
                                settings: settings)
    }

    func testGreenOfferTurnsRedWithLongReturn() {
        let a = offer()
        XCTAssertEqual(a.verdict, .green)
        let r = ReturnTrip.evaluate(a, returnKm: 6.0, returnMinutes: 15, settings: settings)
        XCTAssertEqual(r.cost, 2.40, accuracy: 0.0001)
        XCTAssertEqual(r.revenuePerKm, 9.81 / 13.2, accuracy: 0.0001)
        XCTAssertEqual(r.profit, 9.81 - 7.2 * 0.40 - 2.40, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(r.grossPerHour), 9.81 / (31.0 / 60), accuracy: 0.0001)
        XCTAssertEqual(r.verdict, .red)
    }

    func testZeroReturnKeepsOfferNumbers() {
        let a = offer()
        let r = ReturnTrip.evaluate(a, returnKm: 0, returnMinutes: 0, settings: settings)
        XCTAssertEqual(r.revenuePerKm, a.revenuePerKm, accuracy: 0.0001)
        XCTAssertEqual(r.profit, a.profit, accuracy: 0.0001)
        XCTAssertEqual(r.verdict, a.verdict)
    }

    func testWithoutReturnTimeHourGoalIsLeftOut() {
        let r = ReturnTrip.evaluate(offer(), returnKm: 1.0, returnMinutes: nil, settings: settings)
        XCTAssertNil(r.grossPerHour)
        XCTAssertEqual(r.revenuePerKm, 9.81 / 8.2, accuracy: 0.0001)
    }

    #if !canImport(UberMotoCore)   // usa NotificationService, que fica fora do pacote de Core
    /// O banner pode ser capturado por cima do Uber: nada nele pode virar tarifa, perna ou tempo.
    func testReturnBannerIsOwnLineWithoutFareDistanceOrTime() {
        let r = ReturnTrip.evaluate(offer(), returnKm: 6.0, returnMinutes: 15, settings: settings)
        let banner = NotificationService.returnBanner(r)
        XCTAssertEqual(banner.title, "🏠 Volta para casa: 🔴 Não compensa")
        for line in [banner.title, banner.body] {
            XCTAssertTrue(OfferParser.isOwnLine(line), line)
            XCTAssertFalse(line.contains("R$"), line)
            XCTAssertNil(line.range(of: #"\d\s*(km|min)\b"#, options: .regularExpression), line)
        }
    }
    #endif

    func testNegativeReturnIsClampedToZero() {
        let r = ReturnTrip.evaluate(offer(), returnKm: -3, returnMinutes: nil, settings: settings)
        XCTAssertEqual(r.km, 0)
        XCTAssertEqual(r.cost, 0)
    }
}
