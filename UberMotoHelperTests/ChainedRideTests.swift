import XCTest
#if canImport(UberMotoCore)
@testable import UberMotoCore
#else
@testable import UberMotoHelper
#endif

final class ChainedRideTests: XCTestCase {

    /// R$ 14, busca 2 km e 6 min, viagem 6 km e 14 min, custo 0,50. Lucro 10.
    private func next(pickupMin: Double? = 6) -> OfferAnalysis {
        OfferCalculator.analyze(ParsedOffer(fare: 14, pickupKm: 2, tripKm: 6, pickupMin: pickupMin, tripMin: 14),
                                settings: CostSettings(costPerKm: 0.5))
    }

    func testTimeComesAsRangeAndDistanceCountsOnce() throws {
        let c = ChainedRide.evaluate(next: next(), current: .init(profit: 8, minutes: 30), remainingMinutes: 4)
        XCTAssertEqual(c.addedProfit, 10, accuracy: 0.001)
        let minutes = try XCTUnwrap(c.addedMinutes)
        XCTAssertEqual(minutes.lowerBound, 16, accuracy: 0.001)      // a busca já conta os 4 que faltam
        XCTAssertEqual(minutes.upperBound, 20, accuracy: 0.001)      // a busca começa depois
        XCTAssertEqual(try XCTUnwrap(c.addedPerHour).lowerBound, 30, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(c.addedPerHour).upperBound, 37.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(c.combinedProfit), 18, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(c.combinedPerHour).lowerBound, 18 / (50.0 / 60), accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(c.minutesToFinish).lowerBound, 20, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(c.minutesToFinish).upperBound, 24, accuracy: 0.001)
    }

    /// Já há outra corrida guardada no meio: somar a atual com esta, ou dizer quando tudo termina, seria inventar.
    func testAnotherWaitingRideRemovesTotals() throws {
        let c = ChainedRide.evaluate(next: next(), current: .init(profit: 8, minutes: 30), remainingMinutes: 4, anotherWaiting: true)
        XCTAssertNil(c.combinedProfit)
        XCTAssertNil(c.combinedPerHour)
        XCTAssertNil(c.minutesToFinish)
        XCTAssertEqual(c.addedProfit, 10, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(c.addedMinutes).lowerBound, 14, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(c.addedMinutes).upperBound, 20, accuracy: 0.001)
    }

    func testMissingDataStaysMissing() {
        let noTime = ChainedRide.evaluate(next: next(pickupMin: nil), current: .init(profit: 8, minutes: 30), remainingMinutes: 4)
        XCTAssertNil(noTime.addedPerHour)
        XCTAssertNil(noTime.minutesToFinish)
        XCTAssertNil(ChainedRide.evaluate(next: next(), current: nil, remainingMinutes: nil).addedPerHour)
        let unknownCurrent = ChainedRide.evaluate(next: next(), current: nil, remainingMinutes: 4)
        XCTAssertNil(unknownCurrent.combinedProfit)
        XCTAssertNotNil(unknownCurrent.addedPerHour)
    }

    /// Prejuízo: a faixa continua em ordem.
    func testLossKeepsRangeOrdered() throws {
        let bad = OfferCalculator.analyze(ParsedOffer(fare: 3, pickupKm: 5, tripKm: 5, pickupMin: 10, tripMin: 10),
                                          settings: CostSettings(costPerKm: 0.5))
        let range = try XCTUnwrap(ChainedRide.evaluate(next: bad, current: nil, remainingMinutes: 15).addedPerHour)
        XCTAssertEqual(range.lowerBound, -12, accuracy: 0.001)
        XCTAssertEqual(range.upperBound, -6, accuracy: 0.001)
    }

    // MARK: Tempo medido

    private let t0 = Date(timeIntervalSince1970: 1_797_000_000)

    private func detail(pickup: Bool = true) -> DestinationQueue.Detail {
        var d = DestinationQueue.Detail()
        d.readAt = t0
        d.pickupSeenAt = pickup ? t0.addingTimeInterval(60) : nil
        d.tripStartedAt = t0.addingTimeInterval(600)
        d.tripStartSeen = true
        return d
    }

    func testMeasureNeedsWholeRide() throws {
        let end = t0.addingTimeInterval(600 + 18 * 60)
        func measure(_ d: DestinationQueue.Detail, left: Double?, offered: Double? = 15) -> RideTiming? {
            RideTiming.measure(detail: d, endedAt: end, remainingAtEnd: left, offeredPickup: 5, offeredTrip: offered,
                               origin: "A", destination: "B")
        }
        let sample = try XCTUnwrap(measure(detail(), left: 1))
        XCTAssertEqual(sample.tripMinutes, 18, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(sample.waitMinutes), 10, accuracy: 0.001)
        XCTAssertNil(measure(detail(), left: 9), "a captura caiu no meio da viagem")
        XCTAssertNil(measure(detail(), left: nil))
        XCTAssertNil(measure(detail(pickup: false), left: 1), "não viu o embarque")
        XCTAssertNil(measure(detail(), left: 1, offered: nil))
        var late = detail()
        late.tripStartSeen = false
        XCTAssertNil(measure(late, left: 1), "a captura voltou com a viagem já andando")
    }

    func testFactorNeedsFiveNearbySamples() throws {
        func sample(_ ratio: Double, daysAgo: Double) -> RideTiming {
            RideTiming(startedAt: t0.addingTimeInterval(-daysAgo * 86_400), waitMinutes: nil, tripMinutes: 10 * ratio,
                       offeredPickupMinutes: nil, offeredTripMinutes: 10, origin: nil, destination: nil)
        }
        let four = [1.0, 1.1, 1.2, 1.3].enumerated().map { sample($1, daysAgo: Double($0 + 1)) }
        XCTAssertNil(RideTiming.factor(four, at: t0))
        XCTAssertEqual(try XCTUnwrap(RideTiming.factor(four + [sample(3, daysAgo: 5)], at: t0)).ratio, 1.2, accuracy: 0.001)
        XCTAssertNil(RideTiming.factor(four + [sample(3, daysAgo: 70)], at: t0), "velha")
        XCTAssertNil(RideTiming.factor(four + [sample(3, daysAgo: 5.5)], at: t0), "outro horário")
    }

    func testBairro() {
        XCTAssertEqual(RideTiming.bairro(in: "R. Exemplo B, 1, Bairro Alto, Rio de Janeiro"), "Bairro Alto")
        XCTAssertEqual(RideTiming.bairro(in: "R. Exemplo, 1 - Guarda-mor, Rio de Janeiro - RJ"), "Guarda-mor")
        XCTAssertNil(RideTiming.bairro(in: "R. Exemplo, Rio de Janeiro"))
        XCTAssertNil(RideTiming.bairro(in: "R. Exemplo, 120, Rio de Janeiro"))
        XCTAssertNil(RideTiming.bairro(in: nil))
    }
}
