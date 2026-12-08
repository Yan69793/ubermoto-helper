import SwiftData
import XCTest
@testable import UberMotoHelper

/// Retenção do endereço do passageiro.
@MainActor
final class OfferRecordTests: XCTestCase {

    private func makeRecord(hoursAgo: Double, in context: ModelContext, now: Date) -> OfferRecord {
        var offer = ParsedOffer(fare: 7.02, pickupKm: 1.1, tripKm: 3.2, pickupMin: 4, tripMin: 9)
        offer.pickupAddress = "Rua Exemplo A"
        offer.destinationAddress = "R. Exemplo B"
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

    func testZeroMeansKeepForever() throws {
        let container = try ModelContainer(for: OfferRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let now = Date()
        let old = makeRecord(hoursAgo: 500, in: container.mainContext, now: now)
        OfferRecord.purgeAddresses(olderThan: 0, in: container.mainContext, now: now)
        XCTAssertEqual(old.destinationAddress, "R. Exemplo B")
    }
}
