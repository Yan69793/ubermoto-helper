import SwiftData
import XCTest
@testable import UberMotoHelper

/// Gravação das viagens importadas e limpeza das ofertas antigas (pedido de 11/12/2026).
@MainActor
final class TripRecordTests: XCTestCase {

    /// O contexto não segura o container sozinho (e83fa1b): fica guardado durante o teste.
    private var container: ModelContainer?

    private func makeContext() throws -> ModelContext {
        let made = try ModelContainer(for: OfferRecord.self, TripRecord.self,
                                      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        container = made
        return made.mainContext
    }

    private func resolved(fare: Double, minute: Int, km: Double? = nil, origin: String? = nil,
                          assumed: Bool = true) -> ResolvedTrip {
        var trip = ParsedTrip(fare: fare, hour: 19, minute: minute)
        trip.km = km
        trip.originBairro = origin
        let date = Calendar(identifier: .gregorian).date(from: DateComponents(
            timeZone: TimeZone(identifier: "America/Sao_Paulo"), year: 2026, month: 12, day: 11, hour: 19, minute: minute))!
        return ResolvedTrip(trip: trip, date: date, assumedDay: assumed)
    }

    func testSaveAddsAndRepeatedPrintOnlyFillsGaps() throws {
        let context = try makeContext()
        let first = TripRecord.save([resolved(fare: 9.55, minute: 36), resolved(fare: 24.85, minute: 2)], in: context)
        XCTAssertEqual(first.added, 2)
        XCTAssertEqual(first.updated, 0)

        let second = TripRecord.save([resolved(fare: 9.55, minute: 36, km: 4.01, origin: "Humaitá", assumed: false)],
                                     in: context)
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.updated, 1)

        let all = try context.fetch(FetchDescriptor<TripRecord>())
        XCTAssertEqual(all.count, 2)
        let trip = try XCTUnwrap(all.first { abs($0.fare - 9.55) < 0.001 })
        XCTAssertEqual(try XCTUnwrap(trip.km), 4.01, accuracy: 0.001)
        XCTAssertEqual(trip.originBairro, "Humaitá")
        XCTAssertFalse(trip.assumedDay, "dia lido no print vale mais que o escolhido")
    }

    func testSameTripTwiceInOneBatchIsOneRecord() throws {
        let context = try makeContext()
        let r = TripRecord.save([resolved(fare: 12.29, minute: 15), resolved(fare: 12.29, minute: 15, km: 1.5)],
                                in: context)
        XCTAssertEqual(r.added, 1)
        XCTAssertEqual(r.updated, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TripRecord>()).count, 1)
    }

    func testDatedReimportMovesTripSavedWithAssumedDay() throws {
        let context = try makeContext()
        let cal = Calendar(identifier: .gregorian)
        var assumed = resolved(fare: 9.55, minute: 36)                      // salvo no dia errado (12/12)
        assumed.date = cal.date(byAdding: .day, value: 1, to: assumed.date)!
        TripRecord.save([assumed], in: context)
        let dated = resolved(fare: 9.55, minute: 36, km: 4.01, assumed: false)  // 11/12, lido no print
        let r = TripRecord.save([dated], in: context)
        XCTAssertEqual(r.added, 0)
        XCTAssertEqual(r.updated, 1)
        let all = try context.fetch(FetchDescriptor<TripRecord>())
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.date, dated.date)
        XCTAssertEqual(all.first?.assumedDay, false)
    }

    func testAssumedTripMatchesExistingDatedTrip() throws {
        let context = try makeContext()
        let dated = resolved(fare: 9.55, minute: 36, assumed: false)
        TripRecord.save([dated], in: context)
        var assumed = resolved(fare: 9.55, minute: 36, origin: "Humaitá")
        assumed.date = Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: assumed.date)!
        let r = TripRecord.save([assumed], in: context)
        XCTAssertEqual(r.added, 0)
        let all = try context.fetch(FetchDescriptor<TripRecord>())
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.date, dated.date, "dia lido não é trocado pelo dia escolhido")
        XCTAssertEqual(all.first?.originBairro, "Humaitá")
    }
}
