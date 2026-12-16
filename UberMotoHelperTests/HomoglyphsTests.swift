import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

final class HomoglyphsTests: XCTestCase {

    /// O mesmo cartão real com letras cirílicas no lugar das latinas é lido igual, e sem a troca não seria.
    func testCardWithCyrillicLettersReadsTheSame() throws {
        let broken = OfferParserTests.realUberMotoCard.map {
            $0.replacingOccurrences(of: "km", with: "\u{043A}\u{043C}").replacingOccurrences(of: "e", with: "\u{0435}")
        }
        XCTAssertNil(OfferParser.parse(lines: broken))
        let fixed = Homoglyphs.fold(broken)
        XCTAssertGreaterThan(fixed.replaced, 6)
        XCTAssertEqual(OfferParser.parse(lines: fixed.lines), try XCTUnwrap(OfferParser.parse(lines: OfferParserTests.realUberMotoCard)))
    }

    func testLatinTextAndDigitsAreUntouched() {
        let lines = OfferParserTests.realUberMotoCard + ["São João, 3 à 5", "\u{0417}00 m"]      // З parece 3 e fica como veio
        let result = Homoglyphs.fold(lines)
        XCTAssertEqual(result.lines, lines)
        XCTAssertEqual(result.replaced, 0)
    }
}
