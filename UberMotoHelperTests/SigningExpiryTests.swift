import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

final class SigningExpiryTests: XCTestCase {

    private func profile(_ plist: [String: Any]) throws -> Data {
        let body = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        return Data([0x30, 0x82, 0x00, 0xFF]) + body + Data([0xA0, 0x00, 0x31])   // envelope binário em volta
    }

    func testReadsDateInsideSignedEnvelope() throws {
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        XCTAssertEqual(SigningExpiry.expiration(inProfile: try profile(["ExpirationDate": date, "Name": "x"])), date)
    }

    func testUnreadableProfileGivesNothing() throws {
        XCTAssertNil(SigningExpiry.expiration(inProfile: Data()))
        XCTAssertNil(SigningExpiry.expiration(inProfile: Data("<?xml sem fim".utf8)))
        XCTAssertNil(SigningExpiry.expiration(inProfile: try profile(["Name": "sem data"])))
    }

    func testOnlyFutureRemindersAreScheduled() {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        func count(hoursLeft: Double) -> Int {
            SigningExpiry.reminders(expiration: now.addingTimeInterval(hoursLeft * 3_600), now: now).count
        }
        XCTAssertEqual(count(hoursLeft: 24 * 7), 3)
        XCTAssertEqual(count(hoursLeft: 30), 2)
        XCTAssertEqual(count(hoursLeft: 4), 1)
        XCTAssertEqual(count(hoursLeft: 2), 0)
        XCTAssertEqual(count(hoursLeft: -5), 0)
        let first = SigningExpiry.reminders(expiration: now.addingTimeInterval(72 * 3_600), now: now).first
        XCTAssertEqual(first?.date, now.addingTimeInterval(24 * 3_600))
    }

    /// O banner entra na captura: cada linha tem de ser reconhecida e nenhuma pode ter algarismo.
    func testReminderTextIsOwnLineWithoutDigits() {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        for reminder in SigningExpiry.reminders(expiration: now.addingTimeInterval(1_000_000), now: now) {
            XCTAssertTrue(OfferParser.isOwnLine(reminder.title), reminder.title)
            XCTAssertFalse(reminder.title.contains(where: \.isNumber), reminder.title)
        }
    }
}
