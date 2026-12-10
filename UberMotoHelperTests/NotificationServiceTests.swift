import UserNotifications
import XCTest
@testable import UberMotoHelper

/// Toque na notificação (crashes de 07/12 e 08/12). Só no alvo do app.
final class NotificationServiceTests: XCTestCase {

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

    /// Toque comum numa oferta só abre o app.
    func testTapOnOfferDoesNothing() {
        XCTAssertEqual(NotificationService.route(action: UNNotificationDefaultActionIdentifier,
                                                 category: NotificationService.category, userInfo: [:]), .none)
    }
    // A troca da versão async pela de completion handler não tem teste: as duas têm o mesmo seletor
    // Objective-C, e UNNotificationResponse não tem inicializador público. Prova só no aparelho.
}
