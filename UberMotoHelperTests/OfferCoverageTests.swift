import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

final class OfferCoverageTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_797_000_000)

    private func item(_ minutes: Double, _ fare: Double) -> OfferCoverage.Item {
        .init(date: start.addingTimeInterval(minutes * 60), fare: fare)
    }

    func testTripWithOfferReadBeforeItCounts() {
        let result = OfferCoverage.evaluate(trips: [item(10, 7.40), item(60, 20)], offers: [item(0, 7.02), item(58, 35)])
        XCTAssertEqual(result, .init(trips: 2, matched: 1), "centavos de diferença casam, outra tarifa não")
    }

    /// Uma oferta só não pode explicar duas viagens iguais.
    func testOneOfferExplainsOneTrip() {
        XCTAssertEqual(OfferCoverage.evaluate(trips: [item(5, 9), item(15, 9)], offers: [item(0, 9)]),
                       .init(trips: 2, matched: 1))
        XCTAssertEqual(OfferCoverage.evaluate(trips: [item(5, 9), item(15, 9)], offers: [item(0, 9), item(12, 9)]),
                       .init(trips: 2, matched: 2))
    }

    func testWindowAndHistoryBeforeTheApp() {
        XCTAssertNil(OfferCoverage.evaluate(trips: [item(5, 9)], offers: []))
        XCTAssertNil(OfferCoverage.evaluate(trips: [item(-500, 9)], offers: [item(0, 9)]), "viagem de antes do app não entra")
        XCTAssertEqual(OfferCoverage.evaluate(trips: [item(50, 9)], offers: [item(0, 9)])?.matched, 0, "oferta velha demais")
        XCTAssertEqual(OfferCoverage.evaluate(trips: [item(3, 9)], offers: [item(0, 1), item(12, 9)])?.matched, 0,
                       "oferta lida muito depois da viagem")
    }
}
