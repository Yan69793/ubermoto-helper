import SwiftData
import XCTest
@testable import UberMotoHelper

/// Cópia do histórico: nada se perde na ida e volta, e nada do passageiro sai no arquivo.
@MainActor
final class FullExportTests: XCTestCase {

    private var container: ModelContainer?

    private func makeContext() throws -> ModelContext {
        let made = try ModelContainer(for: OfferRecord.self, TripRecord.self,
                                      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        container = made
        return made.mainContext
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let name = UUID().uuidString
        return (try XCTUnwrap(UserDefaults(suiteName: name)), name)
    }

    private func addTrip(_ fare: Double, minute: Int, to context: ModelContext) {
        var trip = ParsedTrip(fare: fare, hour: 19, minute: minute)
        trip.km = 4.01
        trip.originBairro = "Humaitá"
        let date = Date(timeIntervalSince1970: 1_797_000_000 + Double(minute) * 60)
        TripRecord.save([ResolvedTrip(trip: trip, date: date, assumedDay: false)], in: context)
    }

    func testEveryTripShiftAndCostSurvivesTheRoundTrip() throws {
        let context = try makeContext()
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        addTrip(9.55, minute: 1, to: context)
        addTrip(12.30, minute: 2, to: context)
        let shift = WorkShift(start: Date(timeIntervalSince1970: 1_797_000_000), initialKm: 100, finalKm: 150, costPerKm: 0.5)
        defaults.set(try JSONEncoder().encode([shift]), forKey: FullExport.shiftsKey)
        defaults.set(0.47, forKey: SettingsKeys.costPerKm)
        defaults.set("troca de óleo", forKey: FullExport.serviceLogKey)

        let segment = WatchSegment(start: Date(timeIntervalSince1970: 1_797_000_000),
                                   end: Date(timeIntervalSince1970: 1_797_000_600), reason: "parada")
        let data = try FullExport.data(FullExport.make(trips: context.fetch(FetchDescriptor<TripRecord>()),
                                                       offers: [], watch: [segment], defaults: defaults))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let back = try decoder.decode(FullExport.File.self, from: data)
        XCTAssertEqual(back.trips.map(\.fare), [9.55, 12.30])
        XCTAssertEqual(back.trips.first?.originBairro, "Humaitá")
        XCTAssertEqual(back.shifts.first?.distance, 50)
        XCTAssertFalse(back.shiftsUnreadable)
        XCTAssertEqual(back.costs[SettingsKeys.costPerKm], 0.47)
        XCTAssertNil(back.costs["nmax.km"], "custo não preenchido não vira zero")
        XCTAssertEqual(back.serviceLog, "troca de óleo")
        XCTAssertEqual(back.watch, [segment])
    }

    func testUnreadableShiftsAreReportedInsteadOfLookingEmpty() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data("quebrado".utf8), forKey: FullExport.shiftsKey)
        let file = FullExport.make(trips: [], offers: [], defaults: defaults)
        XCTAssertTrue(file.shiftsUnreadable)
        XCTAssertTrue(file.shifts.isEmpty)
    }

    /// Nome, endereço e nota do passageiro ficam fora da cópia. Dados sintéticos.
    func testPassengerDataNeverLeavesInTheFile() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        var offer = try XCTUnwrap(OfferParser.parse(lines: OfferParserTests.realUberMotoCard))
        offer.destinationAddress = "Rua Sintética do Destino, 77, Bairro, Rio de Janeiro"
        offer.pickupAddress = "Rua Sintética da Busca, 88, Bairro, Rio de Janeiro"
        let record = OfferRecord(analysis: OfferCalculator.analyze(offer, settings: CostSettings()), costPerKm: 0.4,
                                 rawText: "Destino de Passageira Sintética\n4,89 (1478)")
        let text = try XCTUnwrap(String(data: FullExport.data(FullExport.make(trips: [], offers: [record], defaults: defaults)),
                                        encoding: .utf8))
        for secret in ["Sintética", "Passageira", "4,89", "4.89", "1478"] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        XCTAssertTrue(text.contains("\"platformPerKm\" : 1.63"))
        XCTAssertTrue(text.contains("7.02"), "a oferta tem de estar no arquivo, senão o teste não prova nada")
    }
}
