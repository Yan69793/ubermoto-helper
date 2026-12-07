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

    func testZeroMeansKeepForever() throws {
        let container = try ModelContainer(for: OfferRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let now = Date()
        let old = makeRecord(hoursAgo: 500, in: container.mainContext, now: now)
        OfferRecord.purgeAddresses(olderThan: 0, in: container.mainContext, now: now)
        XCTAssertEqual(old.destinationAddress, "R. Exemplo B")
    }
}
