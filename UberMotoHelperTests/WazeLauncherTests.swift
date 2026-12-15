import XCTest
@testable import UberMotoHelper

@MainActor
final class WazeLauncherTests: XCTestCase {
    func testPinnedQueueSurvivesRelaunchAndIgnoresOtherOffers() throws {
        let a = UUID(), b = UUID(), c = UUID()
        var queue = DestinationQueue()
        queue.assign(a, asNext: false)
        queue.assign(b, asNext: true)
        let encoded = try JSONEncoder().encode(queue)
        queue = try JSONDecoder().decode(DestinationQueue.self, from: encoded)
        XCTAssertEqual(queue.current, a)
        XCTAssertEqual(queue.next, b)
        queue.assign(c, asNext: true)
        XCTAssertEqual(queue.current, a)
        queue.advance()
        XCTAssertEqual(queue.current, c)
        XCTAssertNil(queue.next)
        queue.assign(c, asNext: true)
        XCTAssertNil(queue.current)
        XCTAssertEqual(queue.next, c)
    }

    func testPinsCannotOutliveAddressWindow() {
        XCTAssertEqual(DestinationQueue.lifetime(hours: 1), 3600)
        XCTAssertEqual(DestinationQueue.lifetime(hours: 0), 10800)
        XCTAssertEqual(DestinationQueue.lifetime(hours: 24), 10800)
    }

    func testDrivingMinutesNeedBothEndpointsAndValidSeconds() {
        XCTAssertEqual(RouteAssessment.estimatedMinutes(seconds: 90, confirmed: true), 1.5)
        XCTAssertNil(RouteAssessment.estimatedMinutes(seconds: 90, confirmed: false))
        for invalid in [0, -1, Double.nan, Double.infinity] {
            XCTAssertNil(RouteAssessment.estimatedMinutes(seconds: invalid, confirmed: true))
        }
    }

    func testAnswerComesBackBeforeDeadline() async {
        let value = await WazeLauncher.answer(within: 5) { 7 }
        XCTAssertEqual(value, 7)
    }

    /// Consulta que não volta nem respeita cancelamento: o botão do Waze não pode ficar preso.
    func testDeadlineReleasesCallerWhenWorkNeverReturnsInTime() async {
        let started = Date()
        let value: Int? = await WazeLauncher.answer(within: 0.1) {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { continuation.resume(returning: 7) }
            }
        }
        XCTAssertNil(value)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }
}
