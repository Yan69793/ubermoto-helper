import XCTest
@testable import UberMotoHelper

/// O limitador de quadros não perde o último estado da tela.
final class FrameThrottleTests: XCTestCase {

    /// Dois quadros a 0,2 s e mais nenhum: o segundo sai quando a janela abre. Antes ele se perdia.
    func testLastFrameOfAWindowIsDelivered() throws {
        var throttle = FrameThrottle<Int>(gap: 0.5)
        XCTAssertEqual(throttle.arrive(1, at: 10), .forward)
        guard case .hold(wakeAfter: .some(let delay)) = throttle.arrive(2, at: 10.2) else { return XCTFail("tinha de pedir o despertar") }
        XCTAssertEqual(delay, 0.3, accuracy: 0.001)
        XCTAssertEqual(throttle.arrive(3, at: 10.4), .hold(wakeAfter: nil), "um despertar por janela")
        XCTAssertEqual(throttle.wake(at: 10.5), 3, "vale o mais novo")
        XCTAssertNil(throttle.wake(at: 11), "entregue uma vez só")
    }

    func testRateNeverGoesAboveTheGap() {
        var throttle = FrameThrottle<Int>(gap: 0.5)
        var delivered: [Double] = []
        var wakes: [Double] = []
        for step in 0..<600 {                                   // 10 s a 60 quadros por segundo
            let now = Double(step) / 60
            while let due = wakes.first, due <= now {
                wakes.removeFirst()
                if throttle.wake(at: due) != nil { delivered.append(due) }
            }
            switch throttle.arrive(step, at: now) {
            case .forward: delivered.append(now)
            case .hold(wakeAfter: .some(let delay)): wakes.append(now + delay)
            case .hold(wakeAfter: .none): break
            }
        }
        XCTAssertGreaterThan(delivered.count, 15)
        XCTAssertLessThanOrEqual(delivered.count, 21)
        for (a, b) in zip(delivered, delivered.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 0.49) }
    }

    func testStaleWakeAndClearDeliverNothing() {
        var throttle = FrameThrottle<Int>(gap: 0.5)
        _ = throttle.arrive(1, at: 0)
        _ = throttle.arrive(2, at: 0.1)
        XCTAssertEqual(throttle.arrive(3, at: 0.6), .forward)
        _ = throttle.arrive(4, at: 0.7)
        XCTAssertNil(throttle.wake(at: 0.75), "despertar da janela anterior não adianta o quadro novo")
        throttle.clear()
        XCTAssertNil(throttle.wake(at: 1.2), "quadro de stream encerrado não sai")
    }
}
