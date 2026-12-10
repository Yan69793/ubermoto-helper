import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

/// Consenso em sombra (pesquisa de 10/12/2026, ideia 1).
final class OfferConsensusTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testSecondEqualReadingConfirmsWithDelay() {
        var c = OfferConsensus()
        XCTAssertEqual(c.observe(signature: "7.02|4.3", at: t0), .first)
        // Date guarda segundos em Double: 1,6 s volta como 1,6000000238. Compara com tolerância.
        guard case let .confirmed(delay) = c.observe(signature: "7.02|4.3", at: t0.addingTimeInterval(1.6)) else {
            return XCTFail("esperava confirmação")
        }
        XCTAssertEqual(delay, 1.6, accuracy: 0.001)
    }

    func testConfirmedOfferIsNotConfirmedAgain() {
        var c = OfferConsensus()
        _ = c.observe(signature: "7.02|4.3", at: t0)
        _ = c.observe(signature: "7.02|4.3", at: t0.addingTimeInterval(1.5))
        XCTAssertEqual(c.observe(signature: "7.02|4.3", at: t0.addingTimeInterval(3)), .repeated)
    }

    /// Quadro em transição lido como outra oferta, depois a oferta certa de novo.
    func testDifferentReadingWhilePendingIsConflictAndOriginalStillConfirms() {
        var c = OfferConsensus()
        XCTAssertEqual(c.observe(signature: "10.07|7.0", at: t0), .first)
        XCTAssertEqual(c.observe(signature: "10.07|7.1", at: t0.addingTimeInterval(1.5)), .conflict)
        XCTAssertEqual(c.observe(signature: "10.07|7.0", at: t0.addingTimeInterval(3)), .confirmed(delay: 3))
    }

    /// Oferta lida uma vez só nunca confirma, e a seguinte, já fora da validade, conta como primeira.
    func testSingleReadingExpires() {
        var c = OfferConsensus(validity: 12)
        XCTAssertEqual(c.observe(signature: "6.00|1.6", at: t0), .first)
        XCTAssertEqual(c.observe(signature: "6.00|1.6", at: t0.addingTimeInterval(13)), .first)
        XCTAssertEqual(c.observe(signature: "8.50|3.0", at: t0.addingTimeInterval(30)), .first)
    }

    func testWindowKeepsOnlyCapacityReadings() {
        var c = OfferConsensus(capacity: 3)
        _ = c.observe(signature: "a", at: t0)
        _ = c.observe(signature: "b", at: t0.addingTimeInterval(1))
        _ = c.observe(signature: "c", at: t0.addingTimeInterval(2))
        _ = c.observe(signature: "d", at: t0.addingTimeInterval(3))   // "a" sai da janela
        XCTAssertEqual(c.observe(signature: "a", at: t0.addingTimeInterval(4)), .conflict)
    }

    func testConfirmedMemoryExpires() {
        var c = OfferConsensus(memory: 60)
        _ = c.observe(signature: "7.02|4.3", at: t0)
        _ = c.observe(signature: "7.02|4.3", at: t0.addingTimeInterval(2))
        XCTAssertEqual(c.observe(signature: "7.02|4.3", at: t0.addingTimeInterval(70)), .first)
    }
}
