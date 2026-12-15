import XCTest
@testable import UberMotoHelper

@MainActor
final class WazeLauncherTests: XCTestCase {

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
