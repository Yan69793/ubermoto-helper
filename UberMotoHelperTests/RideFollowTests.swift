import SwiftData
import XCTest
@testable import UberMotoHelper

/// Da leitura da tela até a fila guardada e o aviso, passando pelo controlador e pelo banco em memória.
@MainActor
final class RideFollowTests: XCTestCase {
    private var container: ModelContainer!
    private var savedDefaults: [(String, Any?)] = []
    private let keys = [DestinationQueue.key, RideTiming.key, SettingsKeys.followRide, SettingsKeys.pinnedNotice,
                        SettingsKeys.riskAlertEnabled, SettingsKeys.routeCheckEnabled, SettingsKeys.homeAddress, SettingsKeys.addressRetentionHours]

    override func setUp() async throws {
        SettingsStore.register()
        let defaults = UserDefaults.standard
        savedDefaults = keys.map { ($0, defaults.object(forKey: $0)) }
        keys.forEach { defaults.removeObject(forKey: $0) }
        defaults.set(false, forKey: SettingsKeys.riskAlertEnabled)
        defaults.set(false, forKey: SettingsKeys.routeCheckEnabled)
        container = try ModelContainer(for: OfferRecord.self, TripRecord.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    override func tearDown() async throws {
        for (key, value) in savedDefaults {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        container = nil
    }

    private final class Pinned { var current: String?; var next: String? }

    private func makeMonitor(_ pinned: Pinned) -> MonitorController {
        let monitor = MonitorController(dependencies: .init(
            notifyOffer: { _, _, _ in },
            showPinned: { current, next in pinned.current = current; pinned.next = next },
            clearCaptureStopped: {}))
        monitor.attach(container.mainContext)
        return monitor
    }

    private func offer(_ fare: Double, pickupKm: Double = 1.1, to street: String) -> ParsedOffer {
        var o = ParsedOffer(fare: fare, pickupKm: pickupKm, tripKm: 3.2, pickupMin: 4, tripMin: 9)
        o.pickupAddress = "Rua Busca, Bairro, Rio de Janeiro"
        o.destinationAddress = "\(street), 10, Bairro, Rio de Janeiro"
        return o
    }

    private func read(_ o: ParsedOffer, in monitor: MonitorController) throws -> UUID {
        monitor.handle(.init(offer: o, rawText: "oferta de teste"))
        return try XCTUnwrap(monitor.lastRecordUID)
    }

    /// Duas leituras do mesmo painel, como a captura entrega.
    private func panel(_ stage: NavigationReading.Stage, minutes: Double, km: Double = 2, at date: Date, in monitor: MonitorController) {
        for offset in [0.0, 4.0] {
            monitor.handleScreen(.init(navigation: .init(stage: stage, minutes: minutes, km: km), acceptedOffer: nil,
                                       phrases: [], at: date.addingTimeInterval(offset)))
        }
    }

    /// Critério principal do pedido de 15/12/2026.
    func testOfferCNeverReplacesAcceptedB() throws {
        let pinned = Pinned()
        var monitor = makeMonitor(pinned)
        let start = Date.now
        let a = try read(offer(10, to: "Rua A"), in: monitor)
        DestinationQueue.pin(a, next: false, readAt: start)
        panel(.toPickup, minutes: 4, at: start.addingTimeInterval(30), in: monitor)
        panel(.toPickup, minutes: 1, at: start.addingTimeInterval(240), in: monitor)
        panel(.toDestination, minutes: 9, at: start.addingTimeInterval(300), in: monitor)
        let b = try read(offer(20, to: "Rua B"), in: monitor)
        DestinationQueue.pin(b, next: true, readAt: start.addingTimeInterval(400))
        monitor.queueChanged()
        let c = try read(offer(30, to: "Rua C"), in: monitor)
        XCTAssertNotEqual(c, b)
        XCTAssertEqual(DestinationQueue.load().next, b)
        XCTAssertEqual(pinned.next, "Rua B, 10, Bairro, Rio de Janeiro")

        // App encerrado e aberto de novo, com a viagem A ainda em curso.
        monitor = makeMonitor(pinned)
        XCTAssertEqual(pinned.next, "Rua B, 10, Bairro, Rio de Janeiro")
        panel(.toDestination, minutes: 1, at: start.addingTimeInterval(840), in: monitor)
        panel(.toPickup, minutes: 5, at: start.addingTimeInterval(900), in: monitor)

        let queue = DestinationQueue.load()
        XCTAssertEqual(queue.current, b)
        XCTAssertNil(queue.next)
        XCTAssertEqual(queue.previous, a)
        XCTAssertEqual(pinned.current, "Rua B, 10, Bairro, Rio de Janeiro")
        XCTAssertNil(pinned.next)
        XCTAssertEqual(RideTiming.load().count, 1, "a corrida A foi vista do embarque ao fim")
    }

    /// A sequência inteira de um turno, sem toque: A em viagem, B aceita pelo cartão lido na tela, C só oferecida.
    /// B não passa por `DestinationQueue.pin`. Os textos entram pelo processador, como a captura entrega.
    func testAcceptedBEntersAloneAndSurvivesOfferC() throws {
        let pinned = Pinned()
        let monitor = makeMonitor(pinned)
        let processor = FrameProcessor()
        final class Box: @unchecked Sendable { var screens: [FrameProcessor.Screen] = []; var offers: [FrameProcessor.Output] = [] }
        let box = Box()
        processor.onScreen = { box.screens.append($0) }
        processor.onOffer = { box.offers.append($0) }
        let start = Date.now
        var delivered = 0
        /// Um quadro lido. A tela chega à main antes da oferta do mesmo quadro. Devolve quantas ofertas saíram.
        @discardableResult func frame(_ lines: [String], after seconds: Double) -> Int {
            processor.process(.init(lines: lines, minNumberConfidence: 0.9, level: .accurate), frameAt: start.addingTimeInterval(seconds))
            box.screens.forEach { monitor.handleScreen($0) }
            box.screens = []
            let offers = box.offers
            box.offers = []
            offers.forEach { monitor.handle($0) }
            delivered += offers.count
            return offers.count
        }
        /// O painel só vale com duas leituras iguais.
        func uberPanel(_ lines: [String], after seconds: Double) {
            let offers = frame(lines, after: seconds) + frame(lines, after: seconds + 4)
            XCTAssertEqual(offers, 0, "painel não é oferta")
        }

        // A é a atual e a viagem dela está na tela.
        let a = try read(offer(10, to: "Rua A"), in: monitor)
        DestinationQueue.pin(a, next: false, readAt: start)
        uberPanel(NavigationParserTests.pickupPanel, after: 30)
        uberPanel(NavigationParserTests.pickupPanel, after: 240)
        uberPanel(NavigationParserTests.tripPanel, after: 300)
        XCTAssertNotNil(DestinationQueue.load().detail(a)?.tripStartedAt, "A em viagem")
        XCTAssertTrue(DestinationQueue.load().inTrip(start.addingTimeInterval(310)))
        XCTAssertNil(DestinationQueue.load().next, "Próxima corrida vazia")

        // Oferta B. Só oferecida, não ocupa espaço.
        let fromB = frame(OfferParserTests.realUberMotoCard, after: 400)
        XCTAssertEqual(fromB, 1)
        let b = try XCTUnwrap(monitor.lastRecordUID)
        XCTAssertNotEqual(b, a)
        let destinationB = try XCTUnwrap(OfferRecord.record(uid: b, in: container.mainContext)?.destinationAddress)
        XCTAssertTrue(destinationB.contains("Exemplo B"), destinationB)
        XCTAssertNil(DestinationQueue.load().next, "oferta sem aceite não entra")
        XCTAssertNil(DestinationQueue.load().suggestion)

        // Cartão "Viagem encontrada" da própria B. Dentro da deduplicação, não volta como oferta.
        let fromCard = frame(NavigationParserTests.accepted, after: 430)
        XCTAssertEqual(fromCard, 0)
        XCTAssertEqual(monitor.lastRecordUID, b)
        let beforeC = DestinationQueue.load()
        XCTAssertEqual(beforeC.current, a, "A continua atual")
        XCTAssertEqual(beforeC.next, b, "B entrou sozinha como próxima")
        XCTAssertNil(beforeC.suggestion, "guardada, e não sugerida")
        XCTAssertEqual(beforeC.detail(b)?.source, .screen)
        XCTAssertNotNil(beforeC.detail(b)?.acceptedAt)
        XCTAssertEqual(pinned.current, "Rua A, 10, Bairro, Rio de Janeiro")
        XCTAssertEqual(pinned.next, destinationB)

        // A viagem de A segue na tela, e então chega C, só oferecida.
        uberPanel(NavigationParserTests.tripPanel, after: 460)
        XCTAssertEqual(DestinationQueue.load().slots, beforeC.slots)
        let fromC = frame(OfferParserTests.realUberMotoCard2, after: 500)
        XCTAssertEqual(fromC, 1, "C saiu do processador como oferta nova")
        let c = try XCTUnwrap(monitor.lastRecordUID)
        XCTAssertNotEqual(c, b)
        XCTAssertNotEqual(c, a)
        XCTAssertEqual(delivered, 2, "B e C, cada uma uma vez")
        XCTAssertEqual(monitor.offersSeen, 3)
        XCTAssertEqual(try XCTUnwrap(monitor.lastAnalysis?.offer.fare), 10.07, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(OfferRecord.record(uid: c, in: container.mainContext)?.fare), 10.07, accuracy: 0.001)

        let afterC = DestinationQueue.load()
        XCTAssertEqual(afterC.slots, beforeC.slots, "C não mexe nos espaços")
        XCTAssertEqual(afterC.current, a)
        XCTAssertEqual(afterC.next, b)
        XCTAssertNil(afterC.suggestion)
        XCTAssertEqual(afterC.detail(b), beforeC.detail(b))
        XCTAssertEqual(OfferRecord.record(uid: b, in: container.mainContext)?.destinationAddress, destinationB)
        XCTAssertEqual(pinned.next, destinationB)

        // App encerrado e aberto de novo: o que foi gravado devolve as duas.
        let saved = Pinned()
        _ = makeMonitor(saved)
        XCTAssertEqual(DestinationQueue.load().slots, beforeC.slots)
        XCTAssertEqual(saved.current, "Rua A, 10, Bairro, Rio de Janeiro")
        XCTAssertEqual(saved.next, destinationB)
    }

    /// O cartão de aceite vem no mesmo quadro que a oferta, e chega à main antes dela.
    func testAcceptedCardKeepsRideWithoutTouch() throws {
        let pinned = Pinned()
        let monitor = makeMonitor(pinned)
        let o = offer(12.43, to: "Rua A")
        let screen = FrameProcessor.Screen(navigation: nil, acceptedOffer: o, phrases: [], at: .now)
        monitor.handleScreen(screen)
        XCTAssertNil(DestinationQueue.load().current)
        let id = try read(o, in: monitor)
        XCTAssertEqual(DestinationQueue.load().current, id)
        XCTAssertEqual(DestinationQueue.load().detail(id)?.source, .screen)
        XCTAssertEqual(pinned.current, "Rua A, 10, Bairro, Rio de Janeiro")

        // Desfeito pelo motorista com o cartão ainda na tela: não volta sozinho.
        DestinationQueue.update { $0.undo() }
        monitor.handleScreen(screen)
        XCTAssertNil(DestinationQueue.load().current)
    }

    private func card(_ o: ParsedOffer, after seconds: Double = 0) -> FrameProcessor.Screen {
        .init(navigation: nil, acceptedOffer: o, phrases: [], at: Date.now.addingTimeInterval(seconds))
    }

    /// Passada a deduplicação, o mesmo cartão vira outro registro. A não pode ocupar também o espaço de B.
    func testSameAcceptCardReadAgainNeverTakesSecondSlot() throws {
        let monitor = makeMonitor(Pinned())
        let o = offer(7.02, to: "Rua A")
        let first = try read(o, in: monitor)
        monitor.handleScreen(card(o, after: 70))
        let second = try read(o, in: monitor)
        XCTAssertNotEqual(first, second)
        monitor.handleScreen(card(o, after: 73))
        // A rua mal lida no meio também é o mesmo cartão.
        let garbled = offer(7.02, to: "Rua 4")
        _ = try read(garbled, in: monitor)
        monitor.handleScreen(card(garbled, after: 76))
        XCTAssertEqual(DestinationQueue.load().current, first)
        XCTAssertNil(DestinationQueue.load().next)

        let b = offer(20, to: "Rua B")
        let idB = try read(b, in: monitor)
        monitor.handleScreen(card(b, after: 200))
        XCTAssertEqual(DestinationQueue.load().next, idB, "B tem lugar")
    }

    /// App reiniciado com o cartão ainda na tela: a memória do aceite se foi, a fila não.
    func testAcceptCardAfterRelaunchDoesNotDuplicate() throws {
        let o = offer(7.02, to: "Rua A")
        var monitor = makeMonitor(Pinned())
        let first = try read(o, in: monitor)
        monitor.handleScreen(card(o))
        monitor = makeMonitor(Pinned())
        _ = try read(o, in: monitor)
        monitor.handleScreen(card(o, after: 5))
        XCTAssertEqual(DestinationQueue.load().current, first)
        XCTAssertNil(DestinationQueue.load().next)
    }

    /// B e C com a mesma tarifa. O cartão de B não pode guardar o endereço de C.
    func testAcceptCardPicksItsOwnOffer() throws {
        let pinned = Pinned()
        let monitor = makeMonitor(pinned)
        let b = offer(7.02, pickupKm: 1.1, to: "Rua B")
        let idB = try read(b, in: monitor)
        _ = try read(offer(7.02, pickupKm: 2.0, to: "Rua C"), in: monitor)
        _ = try read(offer(7.02, pickupKm: 1.1, to: "Rua D"), in: monitor)
        monitor.handleScreen(card(b, after: 20))
        XCTAssertEqual(DestinationQueue.load().current, idB)
        XCTAssertEqual(pinned.current, "Rua B, 10, Bairro, Rio de Janeiro")
    }

    /// Pelo processador de verdade: dentro da deduplicação o cartão de aceite não volta como oferta, então a rua com
    /// uma letra trocada precisa achar a oferta que já foi lida.
    func testMisreadAcceptCardInsideDedupeWindow() throws {
        func run(_ street: String) throws -> (id: UUID, queue: DestinationQueue) {
            UserDefaults.standard.removeObject(forKey: DestinationQueue.key)
            let monitor = makeMonitor(Pinned())
            let processor = FrameProcessor()
            final class Box: @unchecked Sendable { var screens: [FrameProcessor.Screen] = []; var offers: [FrameProcessor.Output] = [] }
            let box = Box()
            processor.onScreen = { box.screens.append($0) }
            processor.onOffer = { box.offers.append($0) }
            let now = Date()
            let accepted = NavigationParserTests.accepted.map { $0.replacingOccurrences(of: "Exemplo B", with: street) }
            processor.process(.init(lines: OfferParserTests.realUberMotoCard, minNumberConfidence: 0.9, level: .accurate), frameAt: now)
            processor.process(.init(lines: accepted, minNumberConfidence: 0.9, level: .accurate), frameAt: now.addingTimeInterval(30))
            XCTAssertEqual(box.offers.count, 1, "a deduplicação segura o cartão de aceite")
            monitor.handle(try XCTUnwrap(box.offers.first))
            let id = try XCTUnwrap(monitor.lastRecordUID)
            monitor.handleScreen(try XCTUnwrap(box.screens.last { $0.acceptedOffer != nil }))
            return (id, DestinationQueue.load())
        }
        let oneLetter = try run("Exempla B")
        XCTAssertEqual(oneLetter.queue.current, oneLetter.id)
        let worse = try run("Ezempla B")
        XCTAssertNil(worse.queue.current)
        XCTAssertEqual(worse.queue.suggestion, .init(id: worse.id, at: try XCTUnwrap(worse.queue.suggestion).at, seenOnScreen: true))
    }

    /// A aceita e B aceita logo depois, com os mesmos números e outra rua. B não some em silêncio.
    func testTwinRideIsSuggested() throws {
        let monitor = makeMonitor(Pinned())
        let a = offer(7.02, to: "Rua A"), b = offer(7.02, to: "Rua B")
        let idA = try read(a, in: monitor)
        monitor.handleScreen(card(a))
        let idB = try read(b, in: monitor)
        monitor.handleScreen(card(b, after: 30))
        XCTAssertEqual(DestinationQueue.load().current, idA)
        XCTAssertEqual(DestinationQueue.load().suggestion?.id, idB)
    }

    private final class Notices { var uids: [UUID?] = []; var fares: [Double] = [] }

    private func makeMonitor(_ notices: Notices) -> MonitorController {
        let monitor = MonitorController(dependencies: .init(
            notifyOffer: { analysis, _, uid in notices.uids.append(uid); notices.fares.append(analysis.offer.fare) },
            showPinned: { _, _ in },
            clearCaptureStopped: {}))
        monitor.attach(container.mainContext)
        return monitor
    }

    private func recordCount() throws -> Int { try container.mainContext.fetchCount(FetchDescriptor<OfferRecord>()) }

    /// A corrida do Radar volta com "Aceitar": segundo aviso, no mesmo registro e sem contar outra oferta.
    func testReofferAlertsAgainOnTheSameRecord() throws {
        let notices = Notices()
        let monitor = makeMonitor(notices)
        let a = offer(7.02, to: "Rua A")
        let id = try read(a, in: monitor)
        monitor.handle(.init(offer: a, rawText: "de novo", isReoffer: true))
        XCTAssertEqual(notices.uids, [id, id])
        XCTAssertEqual(try recordCount(), 1)
        XCTAssertEqual(monitor.offersSeen, 1)
    }

    /// Com outra oferta no meio, o cartão volta para a que está na tela, sem perder o aceite marcado nela.
    func testReofferBringsItsCardBack() throws {
        let notices = Notices()
        let monitor = makeMonitor(notices)
        let a = offer(7.02, to: "Rua A")
        let idA = try read(a, in: monitor)
        monitor.toggleLastAccepted()
        let idB = try read(offer(20, to: "Rua B"), in: monitor)
        XCTAssertFalse(monitor.lastAccepted)
        monitor.handle(.init(offer: a, rawText: "de novo", isReoffer: true))
        XCTAssertEqual(notices.uids, [idA, idB, idA])
        XCTAssertEqual(monitor.lastRecordUID, idA)
        XCTAssertEqual(monitor.lastAnalysis?.offer.fare, 7.02)
        XCTAssertTrue(monitor.lastAccepted)
        XCTAssertEqual(try recordCount(), 2)
    }

    /// Mesmos números e outra rua é outra corrida: ganha registro próprio.
    func testReofferToAnotherStreetIsANewOffer() throws {
        let notices = Notices()
        let monitor = makeMonitor(notices)
        let id = try read(offer(7.02, to: "Rua A"), in: monitor)
        monitor.handle(.init(offer: offer(7.02, to: "Rua Zebra"), rawText: "outra", isReoffer: true))
        XCTAssertEqual(notices.uids.count, 2)
        XCTAssertNotEqual(notices.uids[1], id)
        XCTAssertEqual(try recordCount(), 2)
    }

    /// A segunda leitura traz o destino que faltava: o registro é completado, e não duplicado.
    func testReofferFillsMissingDestination() throws {
        let monitor = makeMonitor(Notices())
        let full = offer(7.02, to: "Rua A")
        var partial = full
        partial.destinationAddress = nil
        let id = try read(partial, in: monitor)
        monitor.handle(.init(offer: full, rawText: "de novo", isReoffer: true))
        XCTAssertEqual(OfferRecord.record(uid: id, in: container.mainContext)?.destinationAddress, full.destinationAddress)
        XCTAssertEqual(try recordCount(), 1)
    }

    /// Busca e viagem trocadas pelo OCR são a mesma corrida: o registro e os números da primeira leitura ficam.
    func testReofferWithSwappedLegsKeepsTheRecord() throws {
        let notices = Notices()
        let monitor = makeMonitor(notices)
        let a = offer(7.02, to: "Rua A")
        let id = try read(a, in: monitor)
        var swapped = a
        (swapped.pickupKm, swapped.tripKm) = (a.tripKm, a.pickupKm)
        monitor.handle(.init(offer: swapped, rawText: "trocada", isReoffer: true))
        XCTAssertEqual(notices.uids, [id, id])
        XCTAssertEqual(monitor.lastAnalysis?.offer.pickupKm, a.pickupKm)
        XCTAssertEqual(try recordCount(), 1)
    }

    /// O quadro trocado de 07/12 perde o embarque e põe a rua dele no destino. É a mesma corrida, e o destino não muda.
    func testReofferWithPickupStreetAsDestinationKeepsTheRecord() throws {
        let full = offer(7.02, to: "Rua A")
        var swapped = full
        (swapped.pickupKm, swapped.tripKm) = (full.tripKm, full.pickupKm)
        swapped.pickupAddress = nil
        swapped.destinationAddress = full.pickupAddress
        for destination in [full.destinationAddress, nil] {
            let monitor = makeMonitor(Notices())
            var first = full
            first.destinationAddress = destination
            let before = try recordCount()
            let id = try read(first, in: monitor)
            monitor.handle(.init(offer: swapped, rawText: "trocada", isReoffer: true))
            XCTAssertEqual(OfferRecord.record(uid: id, in: container.mainContext)?.destinationAddress, destination)
            XCTAssertEqual(try recordCount(), before + 1)
        }
    }

    /// Mesmos números e outro embarque: o destino de uma não entra no registro da outra.
    func testReofferFromAnotherPickupIsANewOffer() throws {
        let monitor = makeMonitor(Notices())
        let full = offer(7.02, to: "Rua A")
        var partial = full
        partial.pickupAddress = "Avenida Distante, Bairro, Rio de Janeiro"
        partial.destinationAddress = nil
        let id = try read(partial, in: monitor)
        monitor.handle(.init(offer: full, rawText: "outra", isReoffer: true))
        XCTAssertNil(OfferRecord.record(uid: id, in: container.mainContext)?.destinationAddress)
        XCTAssertEqual(try recordCount(), 2)
    }

    /// A primeira leitura não trouxe os minutos. O segundo aviso usa os que a tela mostra agora.
    func testReofferUsesTheMinutesNowRead() throws {
        let monitor = makeMonitor(Notices())
        var slow = offer(7.02, to: "Rua A")
        slow.tripMin = 60
        var partial = slow
        partial.pickupMin = nil
        partial.tripMin = nil
        _ = try read(partial, in: monitor)
        XCTAssertNil(monitor.lastAnalysis?.grossPerHour)
        monitor.handle(.init(offer: slow, rawText: "de novo", isReoffer: true))
        XCTAssertEqual(try XCTUnwrap(monitor.lastAnalysis?.grossPerHour), 7.02 / (64.0 / 60), accuracy: 0.01)
    }

    /// A primeira leitura perdeu a linha "Est. de R$/km". O segundo aviso usa a que a tela mostra agora.
    func testReofferUsesThePerKmNowRead() throws {
        let saved = UserDefaults.standard.object(forKey: SettingsKeys.minPerKm)
        defer { UserDefaults.standard.set(saved, forKey: SettingsKeys.minPerKm) }
        UserDefaults.standard.set(1.5, forKey: SettingsKeys.minPerKm)
        let monitor = makeMonitor(Notices())
        var full = offer(10.07, pickupKm: 1.4, to: "Rua A")
        full.tripKm = 5.4
        let id = try read(full, in: monitor)
        XCTAssertEqual(monitor.lastAnalysis?.reasons, [.lowPerKm])
        full.platformPerKm = 1.50
        monitor.handle(.init(offer: full, rawText: "de novo", isReoffer: true))
        XCTAssertEqual(monitor.lastRecordUID, id, "mesmo registro")
        XCTAssertEqual(monitor.lastAnalysis?.reasons, [])
    }

    /// Destino e R$/km da Uber chegam juntos no segundo aviso. A volta usa os dois, e não só o destino.
    func testReofferReturnUsesWhatCameWithTheLateDestination() async throws {
        let saved = UserDefaults.standard.object(forKey: SettingsKeys.minPerKm)
        defer { UserDefaults.standard.set(saved, forKey: SettingsKeys.minPerKm) }
        UserDefaults.standard.set(1.5, forKey: SettingsKeys.minPerKm)
        UserDefaults.standard.set("Rua Casa, 1, Bairro, Rio de Janeiro", forKey: SettingsKeys.homeAddress)
        let monitor = MonitorController(dependencies: .init(
            notifyOffer: { _, _, _ in },
            drive: { _, _ in RiskCheckService.Drive(km: 0.1, minutes: 1) },
            showPinned: { _, _ in },
            clearCaptureStopped: {}))
        monitor.attach(container.mainContext)
        var full = offer(10.07, pickupKm: 1.4, to: "Rua A")
        full.tripKm = 5.4
        full.platformPerKm = 1.50
        var partial = full
        partial.destinationAddress = nil
        partial.platformPerKm = nil
        _ = try read(partial, in: monitor)
        monitor.handle(.init(offer: full, rawText: "de novo", isReoffer: true))
        for _ in 0..<100 where monitor.returnStatus == .checking { try await Task.sleep(for: .milliseconds(20)) }
        guard case .done(let trip) = monitor.returnStatus else { return XCTFail("volta não calculada") }
        XCTAssertNotEqual(trip.verdict, .red, "o mínimo por km já não corta esta oferta")
    }

    /// Com a oferta ainda no cartão, só o VALE se repete. A área de risco já foi conferida.
    func testReofferDoesNotCheckRiskAgain() async throws {
        UserDefaults.standard.set(true, forKey: SettingsKeys.riskAlertEnabled)
        let first = expectation(description: "primeira checagem")
        var checks = 0
        let monitor = MonitorController(dependencies: .init(
            notifyOffer: { _, _, _ in },
            assessDestination: { _ in
                checks += 1
                if checks == 1 { first.fulfill() }
                return nil
            },
            showPinned: { _, _ in },
            clearCaptureStopped: {}))
        monitor.attach(container.mainContext)
        let a = offer(7.02, to: "Rua A")
        _ = try read(a, in: monitor)
        await fulfillment(of: [first], timeout: 30)
        monitor.handle(.init(offer: a, rawText: "de novo", isReoffer: true))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(checks, 1)
    }

    /// O destino que chega com "Aceitar" passa pela área de risco como oferta. Ninguém aceitou nada ainda.
    func testReofferRiskNoticeIsNotFromAnAcceptedRide() async throws {
        UserDefaults.standard.set(true, forKey: SettingsKeys.riskAlertEnabled)
        let asOffer = expectation(description: "aviso de área da oferta")
        let asAccepted = expectation(description: "nenhum aviso de corrida aceita")
        asAccepted.isInverted = true
        let monitor = MonitorController(dependencies: .init(
            notifyOffer: { _, _, _ in },
            assessDestination: { _ in RiskAssessment(level: .inside(name: "Área Teste", bairro: "Bairro Teste"), approximate: false) },
            notifyRisk: { _, _ in asOffer.fulfill() },
            notifyAcceptedRisk: { _, _ in asAccepted.fulfill() },
            showPinned: { _, _ in },
            clearCaptureStopped: {}))
        monitor.attach(container.mainContext)
        let full = offer(7.02, to: "Rua A")
        var partial = full
        partial.destinationAddress = nil
        _ = try read(partial, in: monitor)
        monitor.handle(.init(offer: full, rawText: "de novo", isReoffer: true))
        await fulfillment(of: [asOffer], timeout: 30)
        await fulfillment(of: [asAccepted], timeout: 0.2)
    }

    /// Cancelada, reoferecida e aceita de novo.
    func testReofferedRideIsSuggested() throws {
        let monitor = makeMonitor(Pinned())
        let a = offer(7.02, to: "Rua A")
        _ = try read(a, in: monitor)
        monitor.handleScreen(card(a))
        DestinationQueue.update { $0.close(.cancelled) }
        let again = try read(a, in: monitor)
        monitor.handleScreen(card(a, after: 200))
        XCTAssertEqual(DestinationQueue.load().suggestion?.id, again)
    }

    /// Relida sem o destino depois: vale o registro que tem o endereço.
    func testAcceptPrefersRecordWithAddress() throws {
        let pinned = Pinned()
        let monitor = makeMonitor(pinned)
        let o = offer(7.02, to: "Rua B")
        var blind = o
        blind.destinationAddress = nil
        let full = try read(o, in: monitor)
        _ = try read(blind, in: monitor)
        monitor.handleScreen(card(blind, after: 70))
        XCTAssertEqual(DestinationQueue.load().current, full)
        XCTAssertNotNil(pinned.current)
    }

    /// Lida primeiro sem destino: o cartão de aceite completa o registro, e B fica com endereço e aviso.
    func testAcceptCardFillsMissingAddress() throws {
        let pinned = Pinned()
        let monitor = makeMonitor(pinned)
        var o = offer(7.02, to: "Rua B")
        o.destinationAddress = "Rua B, 10, Tijuca, Rio de Janeiro"
        var blind = o
        blind.destinationAddress = nil
        let id = try read(blind, in: monitor)
        XCTAssertNil(OfferRecord.record(uid: id, in: container.mainContext)?.destinationBairro)
        monitor.handleScreen(card(o, after: 5))
        XCTAssertEqual(DestinationQueue.load().current, id)
        XCTAssertEqual(OfferRecord.record(uid: id, in: container.mainContext)?.destinationAddress, o.destinationAddress)
        XCTAssertEqual(OfferRecord.record(uid: id, in: container.mainContext)?.destinationBairro, "Tijuca", "endereço tardio também dá o bairro")
        XCTAssertEqual(pinned.current, o.destinationAddress)
    }

    private final class RiskLog { var assessed: [String] = []; var offerAlerts = 0; var offerRoutes = 0; var acceptedRoutes = 0 }

    /// "Rua B" fica dentro de uma área mapeada. O resto, fora. `gate` segura só a consulta de B.
    private func riskMonitor(_ log: RiskLog, alerted: XCTestExpectation, gate: AsyncGate? = nil,
                             route: RouteAssessment? = nil) -> MonitorController {
        UserDefaults.standard.set(true, forKey: SettingsKeys.riskAlertEnabled)
        let monitor = MonitorController(dependencies: .init(
            notifyOffer: { _, _, _ in },
            assessDestination: { destination in
                log.assessed.append(destination)
                guard destination.hasPrefix("Rua B,") else { return RiskAssessment(level: .clear, approximate: false) }
                await gate?.wait()
                return RiskAssessment(level: .inside(name: "Área Teste", bairro: "Bairro Teste"), approximate: false)
            },
            assessRoute: { _, _ in route },
            notifyRisk: { risk, _ in if risk.level != .clear { log.offerAlerts += 1 } },
            notifyRoute: { _, _, _ in log.offerRoutes += 1 },
            notifyAcceptedRisk: { risk, _ in if risk.level != .clear { alerted.fulfill() } },
            notifyAcceptedRoute: { _, _, _ in log.acceptedRoutes += 1 },
            showPinned: { _, _ in },
            clearCaptureStopped: {}))
        monitor.attach(container.mainContext)
        return monitor
    }

    private func withoutDestination(_ o: ParsedOffer) -> ParsedOffer {
        var blind = o
        blind.destinationAddress = nil
        return blind
    }

    private func settle(_ condition: () -> Bool) async throws {
        for _ in 0..<1_500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// O endereço só apareceu no cartão de aceite: a área de risco é conferida nessa hora, uma vez.
    func testLateAddressChecksRisk() async throws {
        let log = RiskLog(), alerted = expectation(description: "alerta do destino")
        let monitor = riskMonitor(log, alerted: alerted)
        let o = offer(7.02, to: "Rua B")
        let id = try read(withoutDestination(o), in: monitor)
        XCTAssertTrue(log.assessed.isEmpty)
        XCTAssertEqual(monitor.returnStatus, .idle)
        monitor.handleScreen(card(o, after: 5))
        monitor.handleScreen(card(o, after: 8))
        await fulfillment(of: [alerted], timeout: 30)
        XCTAssertEqual(log.assessed.count, 1)
        XCTAssertEqual(monitor.lastRisk?.level, .inside(name: "Área Teste", bairro: "Bairro Teste"))
        XCTAssertEqual(monitor.lastAnalysis?.offer.destinationAddress, o.destinationAddress)
        XCTAssertEqual(monitor.returnStatus, .noHome, "a volta também foi refeita")
        XCTAssertEqual(OfferRecord.record(uid: id, in: container.mainContext)?.riskLevel, "inside")
    }

    /// O cartão de aceite chega à main antes da oferta do mesmo quadro: a checagem não pode ser apagada pela oferta.
    func testLateAddressChecksRiskWhenCardComesFirst() async throws {
        let log = RiskLog(), alerted = expectation(description: "alerta do destino")
        let monitor = riskMonitor(log, alerted: alerted)
        let o = offer(7.02, to: "Rua B")
        monitor.handleScreen(card(o))
        let id = try read(withoutDestination(o), in: monitor)
        await fulfillment(of: [alerted], timeout: 30)
        XCTAssertEqual(DestinationQueue.load().current, id)
        XCTAssertEqual(monitor.lastRisk?.level, .inside(name: "Área Teste", bairro: "Bairro Teste"))
    }

    /// C já ocupa o cartão: o alerta de B sai como corrida aceita e o resultado de C continua sendo o de C.
    func testLateRiskOfEarlierRideKeepsCardOfNewest() async throws {
        let log = RiskLog(), alerted = expectation(description: "alerta do destino de B")
        let monitor = riskMonitor(log, alerted: alerted)
        let b = offer(7.02, to: "Rua B"), c = offer(20, to: "Rua C")
        let idB = try read(withoutDestination(b), in: monitor)
        _ = try read(c, in: monitor)
        monitor.handleScreen(card(b, after: 5))
        await fulfillment(of: [alerted], timeout: 30)
        try await settle { monitor.lastRisk != nil }
        XCTAssertEqual(OfferRecord.record(uid: idB, in: container.mainContext)?.riskLevel, "inside")
        XCTAssertEqual(monitor.lastAnalysis?.offer.destinationAddress, c.destinationAddress)
        XCTAssertEqual(monitor.lastRisk?.level, .clear)
        XCTAssertEqual(log.offerAlerts, 0)
    }

    /// C chega com a consulta de B em curso: o alerta de B não se perde e não vai para o cartão de C.
    func testNewOfferDoesNotCancelAcceptedRideCheck() async throws {
        let log = RiskLog(), gate = AsyncGate(), alerted = expectation(description: "alerta do destino de B")
        let monitor = riskMonitor(log, alerted: alerted, gate: gate)
        let b = offer(7.02, to: "Rua B")
        let idB = try read(withoutDestination(b), in: monitor)
        monitor.handleScreen(card(b, after: 5))
        try await settle { log.assessed.count == 1 }
        _ = try read(offer(20, to: "Rua C"), in: monitor)
        try await settle { monitor.lastRisk != nil }
        await gate.open()
        await fulfillment(of: [alerted], timeout: 30)
        XCTAssertEqual(OfferRecord.record(uid: idB, in: container.mainContext)?.riskLevel, "inside")
        XCTAssertEqual(monitor.lastRisk?.level, .clear)
    }

    /// A oferta completa de B entregue logo depois do cartão não repete o aviso.
    func testSameDestinationAlertsOnce() async throws {
        let log = RiskLog(), alerted = expectation(description: "um alerta só")
        let monitor = riskMonitor(log, alerted: alerted)
        let b = offer(7.02, to: "Rua B")
        _ = try read(withoutDestination(b), in: monitor)
        monitor.handleScreen(card(b, after: 5))
        await fulfillment(of: [alerted], timeout: 30)
        _ = try read(b, in: monitor)
        try await settle { monitor.lastRisk != nil }
        XCTAssertEqual(log.assessed.count, 2)
        XCTAssertEqual(monitor.lastRisk?.level, .inside(name: "Área Teste", bairro: "Bairro Teste"), "o cartão continua mostrando")
        XCTAssertEqual(log.offerAlerts, 0)
    }

    /// Outra oferta, com outro valor e o mesmo destino, em menos de 60 s: é outra decisão e avisa de novo.
    func testAnotherOfferToSameDestinationAlertsAgain() async throws {
        let log = RiskLog(), accepted = expectation(description: "nenhuma foi aceita")
        accepted.isInverted = true
        let monitor = riskMonitor(log, alerted: accepted)
        _ = try read(offer(7.02, to: "Rua B"), in: monitor)
        try await settle { log.offerAlerts == 1 }
        _ = try read(offer(9.5, to: "Rua B"), in: monitor)
        try await settle { log.offerAlerts == 2 }
        XCTAssertEqual(log.offerAlerts, 2)
        await fulfillment(of: [accepted], timeout: 0.1)
    }

    func testStopCancelsAcceptedRideCheck() async throws {
        let log = RiskLog(), gate = AsyncGate(), alerted = expectation(description: "nenhum alerta depois de Parar")
        alerted.isInverted = true
        let monitor = riskMonitor(log, alerted: alerted, gate: gate)
        let b = offer(7.02, to: "Rua B")
        let id = try read(withoutDestination(b), in: monitor)
        monitor.handleScreen(card(b, after: 5))
        try await settle { log.assessed.count == 1 }
        monitor.stop()
        await gate.open()
        await fulfillment(of: [alerted], timeout: 0.5)
        XCTAssertNil(OfferRecord.record(uid: id, in: container.mainContext)?.riskLevel)
        XCTAssertTrue(monitor.lastRiskUnverified)
    }

    /// O trajeto da corrida aceita também é conferido, e sem resposta fica "não verificado".
    func testLateAddressChecksRoute() async throws {
        let log = RiskLog(), alerted = expectation(description: "alerta do destino")
        let monitor = riskMonitor(log, alerted: alerted)
        UserDefaults.standard.set(true, forKey: SettingsKeys.routeCheckEnabled)
        let b = offer(7.02, to: "Rua B")
        let id = try read(withoutDestination(b), in: monitor)
        monitor.handleScreen(card(b, after: 5))
        await fulfillment(of: [alerted], timeout: 30)
        try await settle { monitor.routeStatus == .unverified }
        XCTAssertEqual(monitor.routeStatus, .unverified)
        XCTAssertEqual(OfferRecord.record(uid: id, in: container.mainContext)?.routeLevel, "unverified")
    }

    private var routeThroughArea: RouteAssessment {
        RouteAssessment(primary: .init(hits: [.init(name: "Área Dois", bairro: "Bairro Teste", inside: true, closestMeters: 0)],
                                       sampleCount: 1, municipalCoverageVerified: true),
                        alternative: nil, approximate: false)
    }

    func testAcceptedRouteAlertIsIdentified() async throws {
        let log = RiskLog(), alerted = expectation(description: "alerta do destino")
        let monitor = riskMonitor(log, alerted: alerted, route: routeThroughArea)
        UserDefaults.standard.set(true, forKey: SettingsKeys.routeCheckEnabled)
        let b = offer(7.02, to: "Rua B")
        _ = try read(withoutDestination(b), in: monitor)
        monitor.handleScreen(card(b, after: 5))
        await fulfillment(of: [alerted], timeout: 30)
        try await settle { log.acceptedRoutes > 0 }
        XCTAssertEqual(log.acceptedRoutes, 1)
        XCTAssertEqual(log.offerRoutes, 0)
    }

    func testAcceptedTitlesAreDistinctAndIgnoredByParser() throws {
        let risk = NotificationService.riskTitle(accepted: true)
        XCTAssertNotEqual(risk, NotificationService.riskTitle(accepted: false))
        let route = try XCTUnwrap(NotificationService.routeBanner(routeThroughArea, excluding: nil, accepted: true)).title
        XCTAssertNotEqual(route, try XCTUnwrap(NotificationService.routeBanner(routeThroughArea, excluding: nil)).title)
        for title in [risk, route] {
            XCTAssertTrue(title.hasPrefix("Corrida aceita"), title)
            XCTAssertTrue(OfferParser.isOwnLine(title), title)
        }
    }

    /// Guardada sem destino porque o cartão também veio sem. A releitura com endereço completa a mesma corrida.
    func testLaterReadFillsKeptRide() throws {
        let pinned = Pinned()
        let monitor = makeMonitor(pinned)
        let o = offer(7.02, to: "Rua B")
        var blind = o
        blind.destinationAddress = nil
        let id = try read(blind, in: monitor)
        monitor.handleScreen(card(blind, after: 5))
        XCTAssertEqual(DestinationQueue.load().current, id)
        _ = try read(o, in: monitor)
        monitor.handleScreen(card(o, after: 70))
        XCTAssertEqual(DestinationQueue.load().current, id)
        XCTAssertNil(DestinationQueue.load().next)
        XCTAssertEqual(pinned.current, o.destinationAddress)
    }

    /// Endereço já lido não é trocado pelo de outra leitura com os mesmos números.
    func testKnownAddressIsNeverReplaced() throws {
        let pinned = Pinned()
        let monitor = makeMonitor(pinned)
        let a = offer(7.02, to: "Rua A")
        _ = try read(a, in: monitor)
        monitor.handleScreen(card(a))
        let b = offer(7.02, to: "Rua B")
        _ = try read(b, in: monitor)
        monitor.handleScreen(card(b, after: 30))
        XCTAssertEqual(pinned.current, a.destinationAddress)
    }

    /// A guardada sem destino e B aceita com os mesmos números e outro embarque: B não empresta o endereço para A.
    func testFillNeverBorrowsAddressFromAnotherRide() throws {
        let monitor = makeMonitor(Pinned())
        var blind = offer(7.02, to: "Rua A")
        blind.destinationAddress = nil
        let idA = try read(blind, in: monitor)
        monitor.handleScreen(card(blind))
        var b = offer(7.02, to: "Rua B")
        b.pickupAddress = "Rua Margarida, Bairro, Rio de Janeiro"
        let idB = try read(b, in: monitor)
        monitor.handleScreen(card(b, after: 30))
        XCTAssertEqual(DestinationQueue.load().current, idA)
        XCTAssertNil(OfferRecord.record(uid: idA, in: container.mainContext)?.destinationAddress)
        XCTAssertEqual(DestinationQueue.load().suggestion?.id, idB)
    }

    /// O mesmo, com o cartão de B chegando antes da oferta B.
    func testAcceptCardOfAnotherPickupWaitsForItsOffer() throws {
        let monitor = makeMonitor(Pinned())
        var blind = offer(7.02, to: "Rua A")
        blind.destinationAddress = nil
        let idA = try read(blind, in: monitor)
        monitor.handleScreen(card(blind))
        var b = offer(7.02, to: "Rua B")
        b.pickupAddress = "Rua Margarida, Bairro, Rio de Janeiro"
        monitor.handleScreen(card(b, after: 30))
        XCTAssertNil(OfferRecord.record(uid: idA, in: container.mainContext)?.destinationAddress)
        let idB = try read(b, in: monitor)
        XCTAssertNil(OfferRecord.record(uid: idA, in: container.mainContext)?.destinationAddress)
        XCTAssertEqual(DestinationQueue.load().current, idA)
        XCTAssertEqual(DestinationQueue.load().suggestion?.id, idB)
    }

    /// Duas ofertas iguais nos números: um quadro mal lido não troca a sugestão certa.
    func testBadFrameDoesNotReplaceGoodSuggestion() throws {
        let monitor = makeMonitor(Pinned())
        let b = try read(offer(7.02, to: "Rua Primavera"), in: monitor)
        _ = try read(offer(7.02, to: "Rua Margarida"), in: monitor)
        monitor.handleScreen(card(offer(7.02, to: "Rua Primavara"), after: 5))
        XCTAssertEqual(DestinationQueue.load().suggestion?.id, b)
        monitor.handleScreen(card(offer(7.02, to: "Rua Xxxxxxxxx"), after: 8))
        XCTAssertEqual(DestinationQueue.load().suggestion?.id, b)
    }

    /// "Não aceitei" com o cartão mal lido ainda na tela: não pergunta de novo.
    func testDismissedSuggestionDoesNotComeBack() throws {
        let monitor = makeMonitor(Pinned())
        let id = try read(offer(7.02, to: "Rua Primavera"), in: monitor)
        let garbled = offer(7.02, to: "Rua Prxmxvxra")
        monitor.handleScreen(card(garbled, after: 5))
        XCTAssertEqual(DestinationQueue.load().suggestion?.id, id)
        DestinationQueue.update { $0.dismissSuggestion() }
        monitor.handleScreen(card(garbled, after: 8))
        XCTAssertNil(DestinationQueue.load().suggestion)
    }

    /// Sem a rua no cartão e com duas ofertas iguais nos números, ninguém é guardado.
    func testAmbiguousAcceptCardKeepsNothing() throws {
        let monitor = makeMonitor(Pinned())
        _ = try read(offer(7.02, to: "Rua B"), in: monitor)
        _ = try read(offer(7.02, to: "Rua D"), in: monitor)
        var blind = offer(7.02, to: "Rua B")
        blind.destinationAddress = nil
        monitor.handleScreen(card(blind, after: 20))
        XCTAssertNil(DestinationQueue.load().current)
        XCTAssertNil(DestinationQueue.load().next)
        XCTAssertEqual(DestinationQueue.load().suggestion?.seenOnScreen, true, "pede confirmação")
    }

    /// O prazo vence com o Uber na frente: o endereço sai da Central na hora, sem abrir o app.
    func testExpiredRideLeavesNotificationCenter() throws {
        let pinned = Pinned()
        let monitor = makeMonitor(pinned)
        let a = try read(offer(10, to: "Rua A"), in: monitor)
        DestinationQueue.pin(a, next: false, readAt: Date.now.addingTimeInterval(-2.9 * 3_600))
        monitor.queueChanged()
        XCTAssertNotNil(pinned.current)
        monitor.handleScreen(.init(navigation: nil, acceptedOffer: nil, phrases: ["próxima viagem"],
                                   at: Date.now.addingTimeInterval(0.2 * 3_600)))
        XCTAssertNil(DestinationQueue.load().current)
        XCTAssertNil(pinned.current)
    }

    /// Com B já guardada, a oferta C não soma o lucro de A nem promete hora de terminar.
    func testChainedNumbersHideTotalsWithAnotherRideWaiting() throws {
        let monitor = makeMonitor(Pinned())
        let a = try read(offer(10, to: "Rua A"), in: monitor)
        DestinationQueue.pin(a, next: false, readAt: .now)
        panel(.toDestination, minutes: 4, at: Date.now.addingTimeInterval(-10), in: monitor)
        let b = try read(offer(20, to: "Rua B"), in: monitor)
        XCTAssertNotNil(monitor.lastAnalysis?.chained?.combinedProfit)
        DestinationQueue.pin(b, next: true, readAt: .now)
        _ = try read(offer(30, to: "Rua C"), in: monitor)
        XCTAssertNotNil(monitor.lastAnalysis?.chained)
        XCTAssertNil(monitor.lastAnalysis?.chained?.combinedProfit)
        XCTAssertNil(monitor.lastAnalysis?.chained?.minutesToFinish)
    }

    func testOfferThatOnlyDisappearsIsNotAccepted() throws {
        let monitor = makeMonitor(Pinned())
        _ = try read(offer(10, to: "Rua A"), in: monitor)
        monitor.handleScreen(.init(navigation: nil, acceptedOffer: nil, phrases: ["próxima viagem"], at: .now))
        let queue = DestinationQueue.load()
        XCTAssertNil(queue.current)
        XCTAssertNil(queue.next)
        XCTAssertNil(queue.suggestion)
    }

    func testPickupPanelOnlySuggestsMatchingOffer() throws {
        let monitor = makeMonitor(Pinned())
        _ = try read(offer(10, pickupKm: 1.1, to: "Rua A"), in: monitor)
        let b = try read(offer(20, pickupKm: 3.4, to: "Rua B"), in: monitor)
        panel(.toPickup, minutes: 8, km: 3.2, at: Date.now.addingTimeInterval(5), in: monitor)
        let queue = DestinationQueue.load()
        XCTAssertEqual(queue.suggestion?.id, b)
        XCTAssertNil(queue.current, "sugestão não ocupa espaço")
    }

    func testTurnedOffFollowNeverTouchesQueue() throws {
        UserDefaults.standard.set(false, forKey: SettingsKeys.followRide)
        let monitor = makeMonitor(Pinned())
        let a = try read(offer(10, to: "Rua A"), in: monitor)
        let b = try read(offer(20, to: "Rua B"), in: monitor)
        DestinationQueue.pin(a, next: false, readAt: .now)
        DestinationQueue.pin(b, next: true, readAt: .now)
        panel(.toDestination, minutes: 1, at: .now, in: monitor)
        panel(.toPickup, minutes: 5, at: Date.now.addingTimeInterval(60), in: monitor)
        XCTAssertEqual(DestinationQueue.load().current, a)
        XCTAssertEqual(DestinationQueue.load().next, b)
    }

    func testChainedNumbersOnlyDuringFreshTrip() throws {
        let monitor = makeMonitor(Pinned())
        _ = try read(offer(10, to: "Rua A"), in: monitor)
        XCTAssertNil(monitor.lastAnalysis?.chained)
        panel(.toDestination, minutes: 4, at: Date.now.addingTimeInterval(-10), in: monitor)
        _ = try read(offer(20, to: "Rua B"), in: monitor)
        XCTAssertNotNil(monitor.lastAnalysis?.chained?.addedPerHour)
        panel(.toDestination, minutes: 4, at: Date.now.addingTimeInterval(-600), in: monitor)
        _ = try read(offer(21, to: "Rua C"), in: monitor)
        XCTAssertNil(monitor.lastAnalysis?.chained, "painel velho não serve")
    }

    /// O aviso aparece na captura se o motorista puxar a Central: não pode virar oferta nem navegação.
    func testPinnedNoticeIsIgnoredByParsers() throws {
        XCTAssertNil(NotificationService.pinnedNotice(current: nil, next: nil))
        let notice = try XCTUnwrap(NotificationService.pinnedNotice(current: "Rua A, 1 km 5", next: "Rua B, R$ 9"))
        XCTAssertFalse(notice.body.contains("R$"))
        XCTAssertTrue(notice.body.hasPrefix("Destino final da próxima: Rua B"))
        for line in [notice.title] + notice.body.components(separatedBy: "\n") {
            XCTAssertTrue(OfferParser.isOwnLine(line), line)
        }
    }

    /// O processador entrega painel e aceite, e o painel não vira oferta.
    func testProcessorSeparatesPanelFromOffer() {
        let processor = FrameProcessor()
        final class Box: @unchecked Sendable { var screens: [FrameProcessor.Screen] = []; var offers = 0 }
        let box = Box()
        processor.onScreen = { box.screens.append($0) }
        processor.onOffer = { _ in box.offers += 1 }
        let now = Date()
        func reading(_ lines: [String], _ level: OCRService.Level = .accurate) -> OCRService.Reading {
            .init(lines: lines, minNumberConfidence: 0.9, level: level)
        }
        processor.process(reading(NavigationParserTests.pickupPanel), frameAt: now)
        XCTAssertEqual(box.offers, 0)
        XCTAssertEqual(box.screens.last?.navigation?.stage, .toPickup)
        processor.process(reading(NavigationParserTests.accepted), frameAt: now.addingTimeInterval(2))
        XCTAssertEqual(box.offers, 1)
        XCTAssertEqual(box.screens.last?.acceptedOffer?.fare, 7.02)
        // Leitura atrasada e modo rápido não mexem na corrida.
        let count = box.screens.count
        processor.process(reading(NavigationParserTests.tripPanel), frameAt: now.addingTimeInterval(1))
        processor.process(reading(NavigationParserTests.tripPanel, .fast), frameAt: now.addingTimeInterval(3))
        XCTAssertEqual(box.screens.count, count)
    }
}
