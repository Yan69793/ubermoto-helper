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

    /// CI de 16/12: o serviço de notificações travou e a abertura do app ficou 324 s parada esperando.
    func testStuckNotificationServiceDoesNotHoldTheCallerAndKeepsOrder() {
        final class Log: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [String] = []
            func add(_ item: String) { lock.withLock { items.append(item) } }
            var all: [String] { lock.withLock { items } }
        }
        let log = Log()
        let stuck = DispatchSemaphore(value: 0)
        let finished = expectation(description: "fila andou")
        let perform = NotificationService.outbox(on: DispatchQueue(label: "teste.notificacoes"))
        perform { _ in stuck.wait(); log.add(Thread.isMainThread ? "principal" : "remover") }
        perform { _ in log.add(Thread.isMainThread ? "principal" : "agendar"); finished.fulfill() }
        XCTAssertEqual(log.all, [])          // quem chamou seguiu, com o serviço ainda preso
        stuck.signal()
        wait(for: [finished], timeout: 10)
        XCTAssertEqual(log.all, ["remover", "agendar"])
    }

    /// Cada aviso entrega exatamente um trabalho à fila. Chamada direta ao serviço deixaria a conta em zero.
    @MainActor
    func testEveryNoticeGoesThroughTheQueue() {
        let service = NotificationService()
        var jobs = 0
        service.perform = { _ in jobs += 1 }
        func assertOneJob(_ name: String, _ call: () -> Void) {
            jobs = 0
            call()
            XCTAssertEqual(jobs, 1, name)
        }
        assertOneJob("guardadas, sem corrida") { service.showPinned(current: nil, next: nil) }
        assertOneJob("guardadas, com corrida") { service.showPinned(current: "Rua A", next: nil) }
        assertOneJob("captura voltou") { service.clearCaptureStopped() }
        assertOneJob("captura parou") { service.notifyCaptureStopped(after: 60) }
        assertOneJob("leitor travado") { service.notifyOCRStuck() }
        assertOneJob("ofertas vencidas") { service.removeDeliveredOffers(for: [UUID()]) }
        let offer = ParsedOffer(fare: 10, pickupKm: 1, tripKm: 5, pickupMin: 3, tripMin: 12, pickupUnknown: false)
        assertOneJob("oferta") { service.notify(OfferCalculator.analyze(offer, settings: CostSettings()), sound: false) }
        jobs = 0
        service.removeDeliveredOffers(for: [])
        XCTAssertEqual(jobs, 0, "sem oferta vencida não há o que pedir")
    }

    func testDifferentSoundsAndPartialOffer() {
        let sounds = MotoTone.allCases.map { $0.wav() }
        XCTAssertEqual(Set(sounds).count, 6, "alerta de área e captura parada não podem soar como oferta")
        XCTAssertTrue(sounds.allSatisfy { $0.starts(with: "RIFF".utf8) })
        let food = ParsedOffer(fare: 10, pickupKm: 0, tripKm: 5, pickupMin: nil, tripMin: nil, pickupUnknown: true)
        XCTAssertEqual(MotoTone.select(OfferCalculator.analyze(food, settings: CostSettings())), .incomplete)
    }

    /// O som padrão do iPhone é o de qualquer app. Leitura travada usa o da captura parada: nos dois nada é lido.
    func testStuckReaderSoundsLikeStoppedCapture() {
        MotoTone.prepare()
        let content = NotificationService.ocrStuckContent()
        XCTAssertEqual(content.title, "Leitura travada")
        XCTAssertEqual(content.sound, MotoTone.stopped.notification)
        XCTAssertNotEqual(content.sound, .default)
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

    /// Nos dois formatos, inteiro ou quebrado pelo OCR, o banner não vira tarifa nem distância e cada linha é
    /// reconhecida como do próprio app.
    func testOfferBannerNeverLooksLikeAnOffer() throws {
        var timed = try XCTUnwrap(OfferParser.parse(lines: OfferParserTests.realUberMotoCard))
        timed.destinationAddress = "R. Exemplo B, 1, Bangu, Rio de Janeiro"
        let partial = ParsedOffer(fare: 9.09, pickupKm: 0, tripKm: 5.8, pickupUnknown: true)
        var settings = CostSettings()
        settings.limits.minFare = 50
        settings.limits.minPerKm = 50
        let lalamove = try XCTUnwrap(OfferParser.parse(lines: LalamoveParserTests.detail))
        for offer in [timed, partial, lalamove] {
            let analysis = OfferCalculator.analyze(offer, settings: settings)
            for (compact, decisionFirst) in [(true, false), (false, false), (true, true), (false, true)] {
                let banner = NotificationService.offerBanner(analysis, compact: compact, decisionFirst: decisionFirst)
                let lines = [banner.title] + banner.body.components(separatedBy: "\n")
                XCTAssertTrue(lines.contains("Tarifa abaixo do seu mínimo"), "o motivo tem de aparecer")
                XCTAssertTrue(lines.contains("Valor por km abaixo do seu mínimo"), "o motivo tem de aparecer")
                for line in lines {
                    XCTAssertTrue(OfferParser.isOwnLine(line), line)
                    for piece in [line] + line.components(separatedBy: " · ") + line.components(separatedBy: ", ") {
                        XCTAssertNil(OfferParser.extractFare([piece]), piece)
                        XCTAssertNil(OfferParser.extractKm(piece), piece)
                    }
                }
            }
        }
    }

    /// Pedido de 22/12: o título é só a decisão, e os números ficam no corpo.
    func testBannerTitleIsOnlyTheDecision() throws {
        let offer = try XCTUnwrap(OfferParser.parse(lines: OfferParserTests.realUberMotoCard))
        let analysis = OfferCalculator.analyze(offer, settings: CostSettings(costPerKm: 0.40))
        let today = NotificationService.offerBanner(analysis, compact: true, decisionFirst: false)
        XCTAssertEqual(today.title, "🟢 VALE")
        XCTAssertEqual(today.body, "Líquido/h 24,46, lucro 5,30, busca custa 0,44")
        let new = NotificationService.offerBanner(analysis, compact: true, decisionFirst: true)
        XCTAssertEqual(new.title, "🟢 VALE")
        XCTAssertEqual(new.body, "Líquido/h 24,46, 1,63 por km, lucro 5,30, busca custa 0,44\nBairro do destino: Bairro")
    }

    /// Toda oferta aparece na tela. Só a que vale toca som, e só com o som ligado em Ajustes.
    func testEveryOfferShowsAndOnlyTheGoodOneSounds() {
        let all = stride(from: 1.0, through: 20, by: 0.1).map {
            OfferCalculator.analyze(ParsedOffer(fare: $0, pickupKm: 1, tripKm: 5, pickupMin: 3, tripMin: 12), settings: CostSettings())
        }
        for (verdict, title) in [(Verdict.green, "🟢 VALE"), (.yellow, "🟡 NO LIMITE"), (.red, "🔴 NÃO VALE")] {
            guard let analysis = all.first(where: { $0.verdict == verdict }) else { XCTFail("sem oferta \(title)"); continue }
            for uid in [nil, UUID()] {
                let content = NotificationService.offerContent(analysis, sound: true, recordUID: uid)
                XCTAssertEqual(content.title, title)
                XCTAssertEqual(content.interruptionLevel, .active, "passivo não mostra banner")
                XCTAssertEqual(content.sound != nil, verdict == .green, title)
                XCTAssertNil(NotificationService.offerContent(analysis, sound: false, recordUID: uid).sound)
            }
        }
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
