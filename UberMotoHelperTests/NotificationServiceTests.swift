import AppIntents
import CoreVideo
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
        assertOneJob("aviso atendido") { service.acknowledgeCaptureStopped() }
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

    /// O aviso e as duas repetições saem iguais, com a categoria que leva o toque ao seletor.
    func testStoppedNoticeCarriesItsTwoRepeats() {
        MotoTone.prepare()
        for (delay, waits) in [(nil, [nil, 600, 1_200]), (15, [15, 615, 1_215])] as [(TimeInterval?, [TimeInterval?])] {
            let requests = NotificationService.captureStoppedRequests(after: delay)
            XCTAssertEqual(requests.map(\.identifier), CaptureNotice.schedule(after: delay).map(\.id))
            XCTAssertEqual(requests.map { ($0.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval }, waits)
            XCTAssertEqual(requests.filter { $0.trigger?.repeats == true }.count, 0, "depois das duas, silêncio")
            for request in requests {
                XCTAssertEqual(request.content.title, CaptureNotice.stoppedTitle)
                XCTAssertEqual(request.content.body, CaptureNotice.stoppedBody)
                XCTAssertEqual(request.content.categoryIdentifier, NotificationService.captureCategory)
                XCTAssertEqual(request.content.sound, MotoTone.stopped.notification)
                XCTAssertEqual(request.content.interruptionLevel, .active)
            }
        }
    }

    /// Central falsa: o mesmo identificador substitui, e o que sai na hora vai direto para a lista de entregues.
    private final class FakeCenter: NoticeCenter, @unchecked Sendable {
        private(set) var pending: [String: TimeInterval] = [:]
        private(set) var delivered: [String] = []
        var refuses = false
        func schedule(_ request: UNNotificationRequest, done: (@Sendable (Bool) -> Void)?) {
            if !refuses {
                let wait = (request.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval
                pending[request.identifier] = wait
                if wait == nil { delivered.removeAll { $0 == request.identifier }; delivered.append(request.identifier) }
            }
            done?(!refuses)
        }
        func cancel(_ ids: [String]) { ids.forEach { pending[$0] = nil } }
        func withdraw(_ ids: [String]) { delivered.removeAll(where: ids.contains) }
        /// Passa o tempo: o que venceu sai.
        func elapse(_ seconds: TimeInterval) {
            for (id, wait) in pending.sorted(by: { $0.value < $1.value }) {
                pending[id] = wait > seconds ? wait - seconds : nil
                if wait <= seconds { delivered.append(id) }
            }
        }
        var waits: [TimeInterval] { pending.values.sorted() }
    }

    private static func scratchDefaults() -> UserDefaults {
        let name = "avisos-teste"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func service(_ center: FakeCenter) -> NotificationService {
        let service = NotificationService()
        service.perform = { $0(.current()) }
        service.noticeCenter = center
        service.stoppedRings = StoppedRings(defaults: Self.scratchDefaults())
        return service
    }

    func testRepeatsSurviveTheTapAndAreAllCancelledWhenCaptureIsBack() {
        let center = FakeCenter()
        let service = service(center)
        service.notifyCaptureStopped(after: nil)
        XCTAssertEqual(center.delivered, [CaptureNotice.stoppedID])
        XCTAssertEqual(center.waits, [600, 1_200])
        center.elapse(600)
        XCTAssertEqual(center.delivered.count, 2, "a repetição não substitui o aviso imediato")
        service.acknowledgeCaptureStopped()
        XCTAssertEqual(center.delivered, [], "seletor aberto: o que já saiu foi atendido")
        XCTAssertEqual(center.waits, [600], "a leitura ainda não voltou")
        service.clearCaptureStopped()
        XCTAssertEqual(center.pending, [:])

        service.notifyCaptureStopped(after: 15)
        XCTAssertEqual(center.waits, [15, 615, 1_215])
        service.notifyCaptureStopped(after: 150)
        XCTAssertEqual(center.waits, [150, 750, 1_350], "aviso novo troca a série inteira")
        service.acknowledgeCaptureStopped()
        XCTAssertEqual(center.waits, [750, 1_350], "o imediato agendado também foi atendido")
        center.elapse(2_000)
        service.clearCaptureStopped()
        XCTAssertEqual(center.delivered, [], "voltou: nada fica na Central")
    }

    func testReadingOffNoticeIsDeliveredAndReportsRefusal() async {
        let center = FakeCenter()
        let service = service(center)
        let accepted = await service.notifyReadingOff()
        XCTAssertTrue(accepted)
        XCTAssertEqual(center.delivered, [CaptureNotice.checkID])
        service.clearCaptureStopped()
        XCTAssertEqual(center.delivered, [], "com a leitura ligada o aviso do comando não faz sentido")
        center.refuses = true
        let refused = await service.notifyReadingOff()
        XCTAssertFalse(refused)
        XCTAssertEqual(center.delivered, [])
    }

    /// Controlador com as dependências de produção até a Central: da queda ao Parar.
    @MainActor
    func testWholeDropFromControllerToTheCenter() async {
        final class Capture: CaptureControlling {
            var onFrame: (@Sendable (CVPixelBuffer) -> Void)?
            var onStateChange: (@MainActor (ScreenCaptureService.State) -> Void)?
            var onCaptureLost: (@MainActor (_ afterResume: Bool, _ byUser: Bool) -> Void)?
            var onCaptureError: (@MainActor (CaptureFailure.Moment, _ domain: String, _ code: Int) -> Void)?
            var onFrameStats: (@Sendable (ScreenCaptureService.FrameStats) -> Void)?
            @MainActor var canResume: Bool { false }
            @MainActor var isResuming: Bool { false }
            @MainActor func start() { onStateChange?(.picking) }
            @MainActor func stop() { onStateChange?(.idle) }
            @MainActor func resume() -> Bool { false }
        }
        let capture = Capture()
        let monitor = MonitorController(dependencies: .init(requestAuthorization: {}, notificationProblem: { nil },
                                                            isAppActive: { false }),
                                        capture: capture, watch: WatchStore(directory: nil))
        // Depois do init: ele registra categorias na Central de verdade, que no simulador pode demorar.
        let shared = NotificationService.shared
        let center = FakeCenter()
        let perform = shared.perform
        let rings = shared.stoppedRings
        shared.stoppedRings = StoppedRings(defaults: Self.scratchDefaults())
        shared.perform = { $0(.current()) }
        shared.noticeCenter = center
        defer { shared.perform = perform; shared.noticeCenter = nil; shared.stoppedRings = rings }

        capture.onStateChange?(.running)
        XCTAssertEqual(center.waits, [150, 750, 1_350])
        XCTAssertTrue(shared.stoppedRings.hasUpcoming(), "o vigia também deixa aviso agendado")
        capture.onCaptureLost?(false, true)                 // tela apagada com o Uber na frente
        XCTAssertTrue(shared.stoppedRings.isNear(.now, within: 5), "acabou de tocar")
        XCTAssertEqual(center.delivered, [CaptureNotice.stoppedID])
        XCTAssertEqual(center.waits, [600, 1_200])
        await monitor.start()
        capture.onStateChange?(.idle)                       // saiu do seletor sem escolher
        XCTAssertEqual(center.delivered, [])
        XCTAssertEqual(center.waits, [600, 1_200])
        await monitor.start()
        capture.onStateChange?(.running)
        XCTAssertEqual(center.waits, [150, 750, 1_350])
        monitor.stop()
        XCTAssertEqual(center.pending, [:])
        XCTAssertEqual(center.delivered, [])
        XCTAssertFalse(shared.stoppedRings.hasUpcoming())
    }

    /// Em primeiro plano o comando tiraria o mapa da frente com a moto andando.
    func testReadingCheckNeverOpensTheApp() {
        XCTAssertEqual(ReadingCheckIntent.supportedModes, .background)
    }

    func testShiftMarksNeverOpenTheAppAndSaveWhereTheScreenReads() throws {
        XCTAssertEqual(StartShiftIntent.supportedModes, .background)
        XCTAssertEqual(EndShiftIntent.supportedModes, .background)
        let suite = "shiftmark-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        d.set(0.44, forKey: SettingsKeys.costPerKm)
        let start = Date(timeIntervalSince1970: 1_798_900_020)
        XCTAssertEqual(ShiftMarkStore.start(d, now: start), .started(Date(timeIntervalSince1970: 1_798_900_020)))
        XCTAssertEqual(ShiftMarkStore.end(d, now: start.addingTimeInterval(3_600)),
                       .ended(start: start, end: start.addingTimeInterval(3_600)))
        let saved = try JSONDecoder().decode([WorkShift].self, from: XCTUnwrap(d.data(forKey: FullExport.shiftsKey)))
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved[0].costPerKm, 0.44)
    }

    func testReadingOffNoticeOpensThePickerWhenTapped() {
        MotoTone.prepare()
        let content = NotificationService.readingOffContent()
        XCTAssertEqual(content.title, CaptureNotice.checkTitle)
        XCTAssertEqual(content.body, CaptureNotice.checkBody)
        XCTAssertEqual(content.sound, MotoTone.stopped.notification)
        XCTAssertEqual(NotificationService.route(action: UNNotificationDefaultActionIdentifier,
                                                 category: content.categoryIdentifier, userInfo: [:]), .restartCapture)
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
