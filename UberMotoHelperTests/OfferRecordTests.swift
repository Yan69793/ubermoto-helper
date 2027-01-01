import SwiftData
import XCTest
@testable import UberMotoHelper

/// Retenção do endereço do passageiro.
@MainActor
final class OfferRecordTests: XCTestCase {

    private func makeRecord(hoursAgo: Double, in context: ModelContext, now: Date,
                            pickup: String = "Rua Exemplo A", destination: String = "R. Exemplo B") -> OfferRecord {
        var offer = ParsedOffer(fare: 7.02, pickupKm: 1.1, tripKm: 3.2, pickupMin: 4, tripMin: 9)
        offer.pickupAddress = pickup
        offer.destinationAddress = destination
        let analysis = OfferCalculator.analyze(offer, settings: CostSettings())
        let record = OfferRecord(analysis: analysis, costPerKm: 0.40, rawText: "texto com endereço",
                                 date: now.addingTimeInterval(-hoursAgo * 3_600))
        context.insert(record)
        return record
    }

    func testPurgeRemovesOnlyOldAddressesAndKeepsNumbers() throws {
        let container = try ModelContainer(for: OfferRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let now = Date()
        let old = makeRecord(hoursAgo: 30, in: context, now: now)
        let recent = makeRecord(hoursAgo: 2, in: context, now: now)

        OfferRecord.purgeAddresses(olderThan: 24, in: context, now: now)

        XCTAssertNil(old.destinationAddress)
        XCTAssertNil(old.pickupAddress)
        XCTAssertEqual(old.rawText, "")
        XCTAssertEqual(old.fare, 7.02, accuracy: 0.001)      // valores ficam
        XCTAssertEqual(recent.destinationAddress, "R. Exemplo B")
    }

    /// O R$/km da Uber fica no registro mesmo depois de o texto lido ser apagado.
    func testPlatformPerKmOutlivesTheRawText() throws {
        let context = try makeContext()
        let offer = try XCTUnwrap(OfferParser.parse(lines: OfferParserTests.realUberMotoCard))
        let now = Date()
        let record = OfferRecord(analysis: OfferCalculator.analyze(offer, settings: CostSettings()), costPerKm: 0.4,
                                 rawText: "texto", date: now.addingTimeInterval(-30 * 3_600))
        context.insert(record)
        OfferRecord.purgeAddresses(olderThan: 24, in: context, now: now)
        XCTAssertEqual(record.rawText, "")
        XCTAssertEqual(try XCTUnwrap(record.platformPerKm), 1.63, accuracy: 0.001)
    }

    /// Quem guarda o endereço para sempre (prazo 0) não passa pela limpeza, então o bairro já nasce com o registro.
    func testBairroIsFilledWhenTheRecordIsCreated() throws {
        let context = try makeContext()
        let now = Date()
        let r = makeRecord(hoursAgo: 0, in: context, now: now, pickup: "Rua Sintética, 88, BOTAFOGO, Rio de Janeiro - RJ",
                           destination: "Av. Sintética, 77 - Maracana, Rio de Janeiro Iniciar")
        let doubt = makeRecord(hoursAgo: 0, in: context, now: now, pickup: "Rua Sintética, 88, Casa de Fulano, Rio de Janeiro")

        XCTAssertEqual(OfferRecord.purgeAddresses(olderThan: 0, in: context, now: now), [])

        XCTAssertEqual(r.pickupBairro, "Botafogo")
        XCTAssertEqual(r.destinationBairro, "Maracanã", "grava o nome como a Prefeitura escreve")
        XCTAssertNotNil(r.destinationAddress)
        XCTAssertNil(doubt.pickupBairro)
        XCTAssertNil(doubt.destinationBairro)

        OfferRecord.purgeAddresses(olderThan: 24, in: context, now: now.addingTimeInterval(90_000))
        XCTAssertNil(r.destinationAddress)
        XCTAssertEqual(r.destinationBairro, "Maracanã", "a limpeza não apaga o bairro")
    }

    /// Registro de antes do campo existir: a limpeza preenche o bairro e apaga o endereço.
    func testPurgeKeepsOnlyTheBairro() throws {
        let context = try makeContext()
        let now = Date()
        let whole = makeRecord(hoursAgo: 30, in: context, now: now)
        whole.pickupAddress = "Rua Sintética, 88, Botafogo, Rio de Janeiro"
        whole.destinationAddress = "Av. Sintética, 77 - Tijuca, Rio de Janeiro"
        let partial = makeRecord(hoursAgo: 30, in: context, now: now)

        OfferRecord.purgeAddresses(olderThan: 24, in: context, now: now)

        XCTAssertEqual(whole.pickupBairro, "Botafogo")
        XCTAssertEqual(whole.destinationBairro, "Tijuca")
        XCTAssertNil(whole.pickupAddress)
        XCTAssertNil(whole.destinationAddress)
        XCTAssertNil(partial.pickupBairro)
        XCTAssertNil(partial.destinationBairro)
    }

    /// O que fica sem prazo não pode ser rua, nome de pessoa nem a cidade repetida.
    func testPurgeDropsWhatIsNotAnOfficialBairro() throws {
        let context = try makeContext()
        let now = Date()
        let addresses = ["Loja Exemplo, Rua Sintética, Rio de Janeiro",
                         "Rua Sintética, 88, Casa de Fulano, Rio de Janeiro",
                         "Rua Sintética, 88, Rio de Janeiro, Rio de Janeiro"]
        let records = addresses.map { address in
            let r = makeRecord(hoursAgo: 30, in: context, now: now)
            r.pickupAddress = address
            r.destinationAddress = address
            return r
        }

        OfferRecord.purgeAddresses(olderThan: 24, in: context, now: now)

        for r in records {
            XCTAssertNil(r.pickupBairro)
            XCTAssertNil(r.destinationBairro)
            XCTAssertNil(r.destinationAddress)
        }
    }

    func testPurgeReturnsOnlyNewlyPurgedUIDs() throws {
        let context = try makeContext()
        let now = Date()
        let old = makeRecord(hoursAgo: 25, in: context, now: now)
        let other = makeRecord(hoursAgo: 48, in: context, now: now)
        _ = makeRecord(hoursAgo: 24, in: context, now: now)
        _ = makeRecord(hoursAgo: 2, in: context, now: now)
        let expected = try [XCTUnwrap(old.uid), XCTUnwrap(other.uid)]
        XCTAssertTrue(OfferRecord.purgeAddresses(olderThan: 0, in: context, now: now).isEmpty)
        let purged = OfferRecord.purgeAddresses(olderThan: 24, in: context, now: now)
        XCTAssertEqual(purged.count, 2)
        XCTAssertEqual(Set(purged), Set(expected))
        XCTAssertTrue(OfferRecord.purgeAddresses(olderThan: 24, in: context, now: now).isEmpty)
    }

    // MARK: Corridas aceitas

    func testNewRecordIsNotAcceptedAndHasUID() throws {
        let container = try ModelContainer(for: OfferRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let r = makeRecord(hoursAgo: 0, in: container.mainContext, now: Date())
        XCTAssertNil(r.accepted)
        XCTAssertFalse(r.isAccepted)
        XCTAssertNotNil(r.uid)
    }

    func testSetAcceptedByUIDMarksOnlyThatRecord() throws {
        let container = try ModelContainer(for: OfferRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let now = Date()
        let a = makeRecord(hoursAgo: 1, in: context, now: now)
        let b = makeRecord(hoursAgo: 0, in: context, now: now)
        try context.save()

        XCTAssertTrue(OfferRecord.setAccepted(true, uid: try XCTUnwrap(a.uid), in: context))
        XCTAssertTrue(a.isAccepted)
        XCTAssertFalse(b.isAccepted)

        XCTAssertTrue(OfferRecord.setAccepted(false, uid: try XCTUnwrap(a.uid), in: context))
        XCTAssertNil(a.accepted)
        XCTAssertFalse(OfferRecord.setAccepted(true, uid: UUID(), in: context))   // uid inexistente
    }

    /// Registro de antes da mudança (sem uid nem aceite) não entra em "Aceitas" e não quebra o resumo.
    func testLegacyRecordStaysOutOfAccepted() throws {
        let container = try ModelContainer(for: OfferRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let legacy = makeRecord(hoursAgo: 48, in: container.mainContext, now: Date())
        legacy.uid = nil
        legacy.accepted = nil
        XCTAssertFalse(legacy.isAccepted)
        XCTAssertEqual(OfferRecord.summary(of: [legacy].filter(\.isAccepted)), OfferRecord.Summary())
    }

    func testSummaryCountsOnlyGivenRecords() throws {
        let container = try ModelContainer(for: OfferRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let now = Date()
        let seen = makeRecord(hoursAgo: 2, in: context, now: now)
        seen.fare = 100   // oferta só vista, cara: não pode entrar nas contas das aceitas
        let taken1 = makeRecord(hoursAgo: 1, in: context, now: now)
        let taken2 = makeRecord(hoursAgo: 0, in: context, now: now)
        taken1.accepted = true
        taken2.accepted = true

        let all = [seen, taken1, taken2]
        let accepted = OfferRecord.summary(of: all.filter(\.isAccepted))
        XCTAssertEqual(accepted.count, 2)
        XCTAssertEqual(accepted.totalFare, 14.04, accuracy: 0.001)
        XCTAssertEqual(accepted.avgRevenuePerKm, taken1.revenuePerKm, accuracy: 0.001)
        XCTAssertEqual(OfferRecord.summary(of: all).count, 3)
        XCTAssertEqual(OfferRecord.summary(of: []), OfferRecord.Summary())
    }

    func testPendingAcceptsRoundTrip() {
        _ = PendingAccepts.drain()
        let uid = UUID()
        PendingAccepts.add(uid)
        PendingAccepts.add(uid)   // repetido não duplica
        XCTAssertEqual(PendingAccepts.drain(), [uid])
        XCTAssertEqual(PendingAccepts.drain(), [])
    }

    // MARK: Alerta de risco guardado no histórico

    // XCTest cria uma instância por teste. O container precisa sobreviver à inserção e às consultas.
    private var riskContainer: ModelContainer?

    private func makeContext() throws -> ModelContext {
        let container = try ModelContainer(for: OfferRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        riskContainer = container
        return container.mainContext
    }

    // MARK: Conferência da leitura e exportação (pesquisa de 10/12/2026)

    func testNewRecordHasNoReadingLabel() throws {
        let r = makeRecord(hoursAgo: 0, in: try makeContext(), now: Date())
        XCTAssertNil(r.readingLabel)
        r.readingLabel = OfferRecord.readingWrong
        XCTAssertEqual(r.readingLabel, "errada")
    }

    /// A exportação sai do aparelho: nada de endereço, texto lido ou nome de área.
    func testExportCarriesNumbersButNoAddressTextOrZone() throws {
        let context = try makeContext()
        let r = makeRecord(hoursAgo: 1, in: context, now: Date())
        r.accepted = true
        r.readingLabel = OfferRecord.readingRight
        r.riskLevel = "near"
        r.riskZone = "Área Exemplo, Bairro"
        r.routeZones = "Área Exemplo, Bairro"
        let rows = HistoryExport.rows(from: [r])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].fare, 7.02, accuracy: 0.001)
        XCTAssertTrue(rows[0].accepted)
        XCTAssertEqual(rows[0].readingLabel, "certa")
        XCTAssertEqual(rows[0].destinationRiskLevel, "near")
        let json = try XCTUnwrap(String(data: HistoryExport.data(rows), encoding: .utf8))
        for secret in ["Exemplo", "texto com endereço", "Bairro"] {
            XCTAssertFalse(json.contains(secret), secret)
        }
    }

    func testExportIsOrderedByDate() throws {
        let context = try makeContext()
        let now = Date()
        let newer = makeRecord(hoursAgo: 1, in: context, now: now)
        let older = makeRecord(hoursAgo: 5, in: context, now: now)
        let rows = HistoryExport.rows(from: [newer, older])
        XCTAssertEqual(rows.map(\.date), [older.date, newer.date])
    }

    func testLegacyRecordHasNoRiskData() throws {
        let r = makeRecord(hoursAgo: 1, in: try makeContext(), now: Date())
        XCTAssertNil(r.riskLevel)
        XCTAssertNil(r.routeLevel)
        XCTAssertNil(r.destinationRiskText)
        XCTAssertNil(r.routeRiskText)
        XCTAssertFalse(r.hasRiskAlert)
        XCTAssertEqual(r.riskSeverity, 0)
    }

    func testDestinationRiskStates() throws {
        let r = makeRecord(hoursAgo: 0, in: try makeContext(), now: Date())

        r.setRisk(RiskAssessment(level: .inside(name: "Rocinha", bairro: "Rocinha"), approximate: false))
        XCTAssertEqual(r.destinationRiskText, "Dentro de Rocinha")
        XCTAssertEqual(r.riskSeverity, 2)

        r.setRisk(RiskAssessment(level: .near(name: "Vila Alfa", bairro: "Bairro X", meters: 119.6), approximate: true))
        XCTAssertEqual(r.destinationRiskText, "Perto de Vila Alfa, Bairro X, a 120 m (endereço aproximado)")
        XCTAssertEqual(r.riskSeverity, 1)

        r.setRisk(RiskAssessment(level: .clear, approximate: false))
        XCTAssertEqual(r.destinationRiskText, "Nenhuma favela mapeada a menos de 250 m")
        XCTAssertNil(r.riskZone)
        XCTAssertNil(r.riskMeters)       // limpa o resto da checagem anterior
        XCTAssertFalse(r.hasRiskAlert)

        r.setRisk(RiskAssessment(level: .outsideCoverage, approximate: false))
        XCTAssertEqual(r.destinationRiskText, "Fora do município do Rio, sem mapa")

        r.setRisk(nil)
        XCTAssertEqual(r.destinationRiskText, "Não verificado")
        XCTAssertFalse(r.hasRiskAlert)
    }

    func testRouteRiskStates() throws {
        let r = makeRecord(hoursAgo: 0, in: try makeContext(), now: Date())
        typealias Hit = RiskZoneIndex.RouteRisk.Hit

        r.setRoute(.checking)                       // provisório não grava
        XCTAssertNil(r.routeLevel)

        let inside = RouteAssessment(
            primary: .init(hits: [Hit(name: "A", bairro: "B", inside: true, closestMeters: 0),
                                  Hit(name: "C", bairro: "C", inside: false, closestMeters: 90)]),
            alternative: .indeterminate, approximate: false)
        r.setRoute(.done(inside))
        XCTAssertEqual(r.routeLevel, "inside")
        XCTAssertEqual(r.routeZones, "A, B | C")
        XCTAssertEqual(r.routeRiskText, "Passa por A, B | C. Cobertura do trajeto de carro não confirmada. Rota alternativa não verificada.")
        XCTAssertNil(r.routeAltClear)
        XCTAssertTrue(r.hasRiskAlert)

        let near = RouteAssessment(primary: .init(hits: [Hit(name: "C", bairro: "C", inside: false, closestMeters: 90)]),
                                   alternative: .touchesArea, approximate: false)
        r.setRoute(.done(near))
        XCTAssertEqual(r.routeLevel, "near")
        XCTAssertEqual(r.routeRiskText, "Passa perto de C. Cobertura do trajeto de carro não confirmada. As alternativas também passam por área mapeada ou perto dela.")

        r.setRoute(.done(RouteAssessment(primary: .init(), alternative: nil, approximate: false)))
        XCTAssertEqual(r.routeLevel, "unverified")
        XCTAssertEqual(r.routeRiskText, RouteAssessment.unverifiedText)
        XCTAssertNil(r.routeZones)
        XCTAssertFalse(r.hasRiskAlert)

        r.setRoute(.noPickup)
        XCTAssertEqual(r.routeRiskText, "Sem endereço de busca na oferta")
        r.setRoute(.unverified)
        XCTAssertEqual(r.routeRiskText, "Não verificado")
    }

    func testSeverityTakesTheWorseOfDestinationAndRoute() throws {
        let r = makeRecord(hoursAgo: 0, in: try makeContext(), now: Date())
        r.riskLevel = "near"
        r.routeLevel = "inside"
        XCTAssertEqual(r.riskSeverity, 2)
        r.routeLevel = "clear"
        XCTAssertEqual(r.riskSeverity, 1)
    }

    func testSaveByUIDTargetsOnlyThatRecordAndSurvivesAddressPurge() throws {
        let context = try makeContext()
        let now = Date()
        let a = makeRecord(hoursAgo: 30, in: context, now: now)
        let b = makeRecord(hoursAgo: 1, in: context, now: now)
        try context.save()

        OfferRecord.saveRisk(RiskAssessment(level: .inside(name: "Rocinha", bairro: "Rocinha"), approximate: false),
                             uid: try XCTUnwrap(a.uid), in: context)
        OfferRecord.saveRoute(.unverified, uid: try XCTUnwrap(a.uid), in: context)
        XCTAssertEqual(a.riskLevel, "inside")
        XCTAssertEqual(a.routeLevel, "unverified")
        XCTAssertNil(b.riskLevel)                    // a outra oferta não é tocada
        OfferRecord.saveRisk(nil, uid: UUID(), in: context)   // uid inexistente: não quebra
        XCTAssertNil(b.riskLevel)

        // A limpeza de endereços apaga endereço e texto, mas o resultado do alerta (dado público) fica.
        OfferRecord.purgeAddresses(olderThan: 24, in: context, now: now)
        XCTAssertNil(a.destinationAddress)
        XCTAssertEqual(a.riskLevel, "inside")
        XCTAssertEqual(a.riskZone, "Rocinha")
    }

    func testZeroMeansKeepForever() throws {
        let container = try ModelContainer(for: OfferRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let now = Date()
        let old = makeRecord(hoursAgo: 500, in: container.mainContext, now: now)
        OfferRecord.purgeAddresses(olderThan: 0, in: container.mainContext, now: now)
        XCTAssertEqual(old.destinationAddress, "R. Exemplo B")
    }
}
