import XCTest
@testable import UberMotoHelper

/// Parar encerra a sessão inteira, inclusive consultas de mapa que ignoram o cancelamento e respondem tarde.
@MainActor
final class MonitorControllerStopTests: XCTestCase {

    func testRiskFinishedAfterStopDoesNotNotify() async {
        let saved = configure(home: "", risk: true, route: true)
        defer { restore(saved) }
        let gate = AsyncGate()
        let started = expectation(description: "consulta de destino iniciada")
        let unexpected = expectation(description: "nenhum alerta de destino depois de Parar")
        unexpected.isInverted = true
        let dependencies = MonitorController.Dependencies(
            notifyOffer: { _, _, _ in },
            assessDestination: { _ in
                started.fulfill()
                await gate.wait()
                return RiskAssessment(level: .inside(name: "Área Teste", bairro: "Bairro Teste"),
                                      approximate: false)
            },
            notifyRisk: { _, _ in unexpected.fulfill() },
            clearCaptureStopped: {}
        )
        let monitor = MonitorController(dependencies: dependencies)

        monitor.handle(Self.output(pickup: nil, destination: "Destino Teste"), simulated: true)
        await fulfillment(of: [started], timeout: 1)
        XCTAssertEqual(monitor.routeStatus, .noPickup)

        monitor.stop()
        await gate.open()
        await fulfillment(of: [unexpected], timeout: 0.2)

        XCTAssertNil(monitor.lastRisk)
        XCTAssertTrue(monitor.lastRiskUnverified, "consulta interrompida não pode parecer destino sem risco")
        XCTAssertEqual(monitor.routeStatus, .noPickup)
    }

    /// O cartão continua na tela depois de Parar, então o alerta que já saiu não pode sumir dele.
    func testFinishedRiskStaysOnCardAfterStop() async {
        let saved = configure(home: "", risk: true, route: false)
        defer { restore(saved) }
        let notified = expectation(description: "alerta de destino")
        let dependencies = MonitorController.Dependencies(
            notifyOffer: { _, _, _ in },
            assessDestination: { _ in
                RiskAssessment(level: .inside(name: "Área Teste", bairro: "Bairro Teste"), approximate: false)
            },
            notifyRisk: { _, _ in notified.fulfill() },
            clearCaptureStopped: {}
        )
        let monitor = MonitorController(dependencies: dependencies)

        monitor.handle(Self.output(pickup: nil, destination: "Destino Teste"), simulated: true)
        await fulfillment(of: [notified], timeout: 1)
        monitor.stop()

        XCTAssertNotNil(monitor.lastAnalysis)
        XCTAssertEqual(monitor.lastRisk?.level, .inside(name: "Área Teste", bairro: "Bairro Teste"))
        XCTAssertFalse(monitor.lastRiskUnverified)
    }

    /// Destino sem número vai para a consulta que nunca diz "livre". Com número, segue a consulta de sempre.
    func testLalamoveStreetWithoutNumberUsesApproximateCheck() async {
        let saved = configure(home: "", risk: true, route: false)
        defer { restore(saved) }
        for (lalamove, destination, expected) in [(true, "Rua Exemplo, Bairro, Rio de Janeiro", "rua"),
                                                  (true, "Rua Exemplo, 10, Bairro, Rio de Janeiro", "porta"),
                                                  (false, "Rua Exemplo, Bairro, Rio de Janeiro", "porta")] {
            let asked = expectation(description: "consulta \(expected)")
            let used = Used()
            let monitor = MonitorController(dependencies: .init(
                notifyOffer: { _, _, _ in },
                assessDestination: { _ in used.items.append("porta"); asked.fulfill(); return nil },
                assessStreet: { _ in used.items.append("rua"); asked.fulfill(); return nil },
                clearCaptureStopped: {}))
            var offer = ParsedOffer(fare: 11.74, pickupKm: 3, tripKm: 6.7)
            offer.isLalamove = lalamove
            offer.destinationAddress = destination
            monitor.handle(.init(offer: offer, rawText: "teste"), simulated: true)
            await fulfillment(of: [asked], timeout: 1)
            XCTAssertEqual(used.items, [expected])
        }
    }

    @MainActor private final class Used { var items: [String] = [] }

    func testStreetPointNeverProvesClear() {
        XCTAssertNil(RiskCheckService.streetLevel(.clear))
        XCTAssertNil(RiskCheckService.streetLevel(nil))
        XCTAssertEqual(RiskCheckService.streetLevel(.inside(name: "A", bairro: "B")), .inside(name: "A", bairro: "B"))
    }

    func testLalamoveListShowsOnMonitorAndClearsOnStop() {
        let monitor = MonitorController(dependencies: .init(clearCaptureStopped: {}))
        let card = LalamoveParser.Card(pickupKm: 3, fare: 11.74, pickupBairro: "Botafogo", destinationBairro: "Centro")
        var screen = FrameProcessor.Screen(navigation: nil, acceptedOffer: nil, phrases: [], at: .now)
        screen.lalamoveCards = [card]
        monitor.handleScreen(screen)
        XCTAssertEqual(monitor.lalamoveCards, [card])
        XCTAssertNil(monitor.lastAnalysis, "a lista não vira oferta")
        monitor.stop()
        XCTAssertTrue(monitor.lalamoveCards.isEmpty)
    }

    /// Oferta que saiu do processador antes do Parar e chega à main depois dele.
    func testOfferFromEndedSessionIsIgnored() {
        var notified = 0
        let monitor = MonitorController(dependencies: .init(notifyOffer: { _, _, _ in notified += 1 },
                                                            clearCaptureStopped: {}))
        var output = Self.output(pickup: nil, destination: nil)
        output.epoch = 0
        monitor.stop()
        monitor.handle(output, simulated: true)

        XCTAssertNil(monitor.lastAnalysis)
        XCTAssertEqual(notified, 0)

        output.epoch = 1
        monitor.handle(output, simulated: true)
        XCTAssertEqual(notified, 1, "oferta da sessão em curso tem de avisar")
    }

    /// Os dois mínimos valem sem ninguém abrir Ajustes, e o motorista pode desligar.
    func testMinimumsAreOnByDefault() throws {
        let keys = [SettingsKeys.minFare, SettingsKeys.minPerKm]
        let saved = keys.map { ($0, UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[$0]) }
        defer { saved.forEach { UserDefaults.standard.set($0.1, forKey: $0.0) } }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        SettingsStore.register()
        XCTAssertEqual(SettingsStore.current().limits, DriverLimits(minFare: 10, minPerKm: 1.5))
        // A meta inicial não pode nascer sem efeito, abaixo do mínimo por km (30/12). Lê o valor registrado, não o do aparelho.
        let initial = UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
        let goal = try XCTUnwrap(initial[SettingsKeys.minRevenuePerKm] as? Double), floor = try XCTUnwrap(initial[SettingsKeys.minPerKm] as? Double)
        XCTAssertGreaterThanOrEqual(goal, floor)
        XCTAssertFalse(DriverLimits.goalHasNoEffectOnOffer(goal: goal, minPerKm: floor))
        keys.forEach { UserDefaults.standard.set(0.0, forKey: $0) }
        XCTAssertEqual(SettingsStore.current().limits, DriverLimits())
    }

    /// O ajuste antigo "Não avisar ofertas vermelhas" pode estar ligado no iPhone e não pode mais calar a oferta.
    func testRedOfferIsAlwaysNotified() {
        let saved = UserDefaults.standard.object(forKey: "notifyOnlyGreenYellow")
        UserDefaults.standard.set(true, forKey: "notifyOnlyGreenYellow")
        defer { UserDefaults.standard.set(saved, forKey: "notifyOnlyGreenYellow") }
        var verdicts: [Verdict] = []
        let monitor = MonitorController(dependencies: .init(notifyOffer: { analysis, _, _ in verdicts.append(analysis.verdict) },
                                                            clearCaptureStopped: {}))
        let offer = ParsedOffer(fare: 2, pickupKm: 5, tripKm: 5, pickupMin: 15, tripMin: 15)
        monitor.handle(.init(offer: offer, rawText: "teste"), simulated: true)
        XCTAssertEqual(verdicts, [.red])
    }

    func testRouteFinishedAfterStopDoesNotNotify() async {
        let saved = configure(home: "", risk: true, route: true)
        defer { restore(saved) }
        let gate = AsyncGate()
        let started = expectation(description: "consulta de trajeto iniciada")
        let unexpected = expectation(description: "nenhum alerta de trajeto depois de Parar")
        unexpected.isInverted = true
        let dependencies = MonitorController.Dependencies(
            notifyOffer: { _, _, _ in },
            assessDestination: { _ in nil },
            assessRoute: { _, _ in
                started.fulfill()
                await gate.wait()
                let hit = RiskZoneIndex.RouteRisk.Hit(name: "Área Teste", bairro: "Bairro Teste",
                                                       inside: true, closestMeters: 0)
                return RouteAssessment(primary: RiskZoneIndex.RouteRisk(hits: [hit], sampleCount: 1),
                                       alternative: nil, approximate: false)
            },
            notifyRoute: { _, _, _ in unexpected.fulfill() },
            clearCaptureStopped: {}
        )
        let monitor = MonitorController(dependencies: dependencies)

        monitor.handle(Self.output(pickup: "Busca Teste", destination: "Destino Teste"), simulated: true)
        await fulfillment(of: [started], timeout: 1)
        XCTAssertEqual(monitor.routeStatus, .checking)

        monitor.stop()
        await gate.open()
        await fulfillment(of: [unexpected], timeout: 0.2)

        XCTAssertEqual(monitor.routeStatus, .unverified)
    }

    func testReturnFinishedAfterStopIsNotShown() async {
        let saved = configure(home: "Casa Teste", risk: false, route: false)
        defer { restore(saved) }
        let gate = AsyncGate()
        let started = expectation(description: "consulta de volta iniciada")
        let dependencies = MonitorController.Dependencies(
            notifyOffer: { _, _, _ in },
            drive: { _, _ in
                started.fulfill()
                await gate.wait()
                return RiskCheckService.Drive(km: 4.2, minutes: 12)
            },
            clearCaptureStopped: {}
        )
        let monitor = MonitorController(dependencies: dependencies)

        monitor.handle(Self.output(pickup: "Busca Teste", destination: "Destino Teste"), simulated: true)
        await fulfillment(of: [started], timeout: 1)
        XCTAssertEqual(monitor.returnStatus, .checking)

        monitor.stop()
        await gate.open()
        try? await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(monitor.returnStatus, .unverified)
    }

    /// A volta vazia fica só no cartão. A oferta tem um aviso, com a cor dela, mesmo quando a volta não compensa.
    func testReturnStaysOnTheCardAndTheOfferHasOneNotice() async {
        let saved = configure(home: "Casa Teste", risk: false, route: false)
        defer { restore(saved) }
        let cases: [(fare: Double, km: Double, minutes: Double, offer: Verdict, withReturn: Verdict)] = [
            (10, 0.5, 1, .green, .green), (10, 20, 40, .green, .red), (2, 0.5, 1, .red, .red)]
        for item in cases {
            var notices: [Verdict] = []
            let monitor = MonitorController(dependencies: .init(
                notifyOffer: { analysis, _, _ in notices.append(analysis.verdict) },
                drive: { _, _ in RiskCheckService.Drive(km: item.km, minutes: item.minutes) },
                clearCaptureStopped: {}))
            var offer = ParsedOffer(fare: item.fare, pickupKm: 1, tripKm: 5, pickupMin: 3, tripMin: 12)
            offer.destinationAddress = "Destino Teste"
            monitor.handle(.init(offer: offer, rawText: "teste"), simulated: true)
            for _ in 0..<100 where monitor.returnStatus == .checking { try? await Task.sleep(for: .milliseconds(20)) }
            guard case .done(let trip) = monitor.returnStatus else { XCTFail("volta não calculada, \(item)"); continue }
            XCTAssertEqual(trip.verdict, item.withReturn, "\(item)")
            XCTAssertEqual(notices, [item.offer], "\(item)")
        }
    }

    private static func output(pickup: String?, destination: String?) -> FrameProcessor.Output {
        var offer = ParsedOffer(fare: 7.02, pickupKm: 1.1, tripKm: 3.2, pickupMin: 4, tripMin: 9)
        offer.pickupAddress = pickup
        offer.destinationAddress = destination
        return FrameProcessor.Output(offer: offer, rawText: "oferta de teste")
    }

    private func configure(home: String, risk: Bool, route: Bool) -> [(key: String, value: Any?)] {
        let keys = [SettingsKeys.homeAddress, SettingsKeys.riskAlertEnabled, SettingsKeys.routeCheckEnabled]
        let defaults = UserDefaults.standard
        let saved = keys.map { (key: $0, value: defaults.object(forKey: $0)) }
        SettingsStore.register()
        defaults.set(home, forKey: SettingsKeys.homeAddress)
        defaults.set(risk, forKey: SettingsKeys.riskAlertEnabled)
        defaults.set(route, forKey: SettingsKeys.routeCheckEnabled)
        return saved
    }

    private func restore(_ saved: [(key: String, value: Any?)]) {
        let defaults = UserDefaults.standard
        for item in saved {
            if let value = item.value {
                defaults.set(value, forKey: item.key)
            } else {
                defaults.removeObject(forKey: item.key)
            }
        }
    }
}

/// Portão que também funciona se for aberto entre o início da espera e o registro da continuação.
actor AsyncGate {
    private var opened = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}
