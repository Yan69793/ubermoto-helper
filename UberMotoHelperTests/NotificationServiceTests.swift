import UserNotifications
import XCTest
@testable import UberMotoHelper

/// Toque na notificação (crashes de 07/12 e 08/12). Só no alvo do app.
final class NotificationServiceTests: XCTestCase {

    func testPinUsesOriginalOfferAndRejectsOldBanner() throws {
        let id = UUID()
        let info: [AnyHashable: Any] = ["recordUID": id.uuidString, "created": Date.now.timeIntervalSince1970]
        XCTAssertEqual(NotificationService.route(action: NotificationService.pinNext,
                       category: NotificationService.destinationCategory, userInfo: info), .pin(id, next: true))
        XCTAssertEqual(NotificationService.route(action: NotificationService.pinNext,
                       category: NotificationService.category, userInfo: info), .none)
        XCTAssertEqual(NotificationService.route(action: NotificationService.pinCurrent,
                       category: NotificationService.destinationCategory,
                       userInfo: ["recordUID": id.uuidString, "created": 1.0]), .none)
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = UUID()
        DestinationQueue.pin(first, next: false, defaults: defaults)
        DestinationQueue.pin(id, next: true, defaults: defaults)
        let data = try XCTUnwrap(defaults.data(forKey: DestinationQueue.key))
        let queue = try JSONDecoder().decode(DestinationQueue.self, from: data)
        XCTAssertEqual(queue.current, first)
        XCTAssertEqual(queue.next, id)
    }

    func testDifferentSoundsAndPartialOffer() {
        let sounds = MotoTone.allCases.map { $0.wav() }
        XCTAssertEqual(Set(sounds).count, 4)
        XCTAssertTrue(sounds.allSatisfy { $0.starts(with: "RIFF".utf8) })
        let food = ParsedOffer(fare: 10, pickupKm: 0, tripKm: 5, pickupMin: nil, tripMin: nil, pickupUnknown: true)
        XCTAssertEqual(MotoTone.select(OfferCalculator.analyze(food, settings: CostSettings())), .incomplete)
    }

    func testAcceptActionWithRecordRoutesToAccept() {
        let uid = UUID()
        let route = NotificationService.route(action: NotificationService.acceptAction,
                                              category: NotificationService.category,
                                              userInfo: ["recordUID": uid.uuidString])
        XCTAssertEqual(route, .accept(uid))
    }

    func testAcceptActionWithoutValidRecordDoesNothing() {
        XCTAssertEqual(NotificationService.route(action: NotificationService.acceptAction,
                                                 category: NotificationService.category,
                                                 userInfo: ["recordUID": "não é uuid"]), .none)
        XCTAssertEqual(NotificationService.route(action: NotificationService.acceptAction,
                                                 category: NotificationService.category, userInfo: [:]), .none)
    }

    func testTapOnCaptureStoppedRestarts() {
        XCTAssertEqual(NotificationService.route(action: UNNotificationDefaultActionIdentifier,
                                                 category: NotificationService.captureCategory, userInfo: [:]),
                       .restartCapture)
    }

    func testNotificationProblem() {
        func problem(_ authorized: Bool?, banner: Bool = true, sound: Bool = true, wants: Bool = true) -> NotificationProblem? {
            .evaluate(authorized: authorized, banner: banner, sound: sound, wantsSound: wants)
        }
        XCTAssertNil(problem(true))
        XCTAssertNil(problem(nil, banner: false, sound: false), "o iPhone ainda não perguntou")
        XCTAssertEqual(problem(false), .denied)
        XCTAssertEqual(problem(true, banner: false, sound: false), .noBanner)
        XCTAssertEqual(problem(true, sound: false), .noSound)
        XCTAssertNil(problem(true, sound: false, wants: false), "som desligado no app de propósito não é problema")
    }

    /// Toque comum numa oferta só abre o app.
    func testTapOnOfferDoesNothing() {
        XCTAssertEqual(NotificationService.route(action: UNNotificationDefaultActionIdentifier,
                                                 category: NotificationService.category, userInfo: [:]), .none)
    }
    // A troca da versão async pela de completion handler não tem teste: as duas têm o mesmo seletor
    // Objective-C, e UNNotificationResponse não tem inicializador público. Prova só no aparelho.
}
