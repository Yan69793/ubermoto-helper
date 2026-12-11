import XCTest
@testable import UberMotoHelper

/// Da leitura até o aviso, sem Vision: leitura do modo rápido não avisa, leitura precisa atrasada ainda
/// avisa enquanto o quadro é recente, e o alerta de leitor travado sai uma vez por episódio.
final class FrameProcessorPipelineTests: XCTestCase {

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var _offers: [FrameProcessor.Output] = []
        private var _events: [CaptureEvent] = []
        private var _texts: [String] = []
        private var _stuck = 0
        func add(_ o: FrameProcessor.Output) { lock.withLock { _offers.append(o) } }
        func add(_ e: CaptureEvent) { lock.withLock { _events.append(e) } }
        func add(_ t: String) { lock.withLock { _texts.append(t) } }
        func addStuck() { lock.withLock { _stuck += 1 } }
        var offers: [FrameProcessor.Output] { lock.withLock { _offers } }
        var events: [CaptureEvent] { lock.withLock { _events } }
        var texts: [String] { lock.withLock { _texts } }
        var stuck: Int { lock.withLock { _stuck } }
    }

    private func makeProcessor() -> (FrameProcessor, Collector) {
        let processor = FrameProcessor()
        let collector = Collector()
        processor.onOffer = { collector.add($0) }
        processor.onMetric = { collector.add($0) }
        processor.onDebugText = { collector.add($0) }
        processor.onOCRStuck = { collector.addStuck() }
        return (processor, collector)
    }

    private func card(_ level: OCRService.Level) -> OCRService.Reading {
        OCRService.Reading(lines: OfferParserTests.realUberMotoCard, minNumberConfidence: 0.9, level: level)
    }

    /// Prova de duas pontas: o mesmo cartão avisa pelo preciso e NÃO avisa pelo rápido.
    func testFastReadingIsShadowOnly() {
        let (processor, collector) = makeProcessor()
        processor.process(card(.fast), frameAt: Date())
        XCTAssertTrue(collector.offers.isEmpty)
        XCTAssertTrue(collector.events.contains(.ocrFallback("oferta lida só pelo rápido, não avisada")))
        XCTAssertFalse(collector.events.contains { if case .offerDelivered = $0 { return true } else { return false } })
        XCTAssertFalse(collector.events.contains { if case .consensus = $0 { return true } else { return false } })
        XCTAssertEqual(collector.texts.last?.hasPrefix("[modo rápido"), true)

        // A leitura rápida não gastou a deduplicação: a precisa do mesmo cartão ainda avisa.
        processor.process(card(.accurate), frameAt: Date())
        XCTAssertEqual(collector.offers.count, 1)
        XCTAssertEqual(try XCTUnwrap(collector.offers.first).offer.fare, 7.02, accuracy: 0.001)
    }

    func testAccurateReadingAlertsOnceThenDedupes() {
        let (processor, collector) = makeProcessor()
        processor.process(card(.accurate), frameAt: Date())
        processor.process(card(.accurate), frameAt: Date())
        XCTAssertEqual(collector.offers.count, 1)
        XCTAssertTrue(collector.events.contains(.offerRepeated))
    }

    /// Preciso que estourou o prazo e voltou com o quadro ainda recente: avisa (era a regressão do 5a0b3be).
    func testLateAccurateStillAlertsWhileFrameIsFresh() {
        let (processor, collector) = makeProcessor()
        let frameAt = Date()
        processor.lateAccurate(card(.accurate), frameAt: frameAt, now: frameAt.addingTimeInterval(12))
        XCTAssertEqual(collector.offers.count, 1)
        XCTAssertTrue(collector.events.contains(.ocrFallback("preciso atrasado, aproveitado")))
    }

    func testLateAccurateTooOldIsDropped() {
        let (processor, collector) = makeProcessor()
        let frameAt = Date()
        processor.lateAccurate(card(.accurate), frameAt: frameAt,
                               now: frameAt.addingTimeInterval(processor.lateResultMaxAge + 1))
        XCTAssertTrue(collector.offers.isEmpty)
        XCTAssertTrue(collector.events.contains(.ocrFallback("preciso atrasado, descartado por idade")))
    }

    /// Leitura atrasada e leitura normal do mesmo cartão não viram dois avisos.
    func testLateAccurateDoesNotDuplicateAnAlert() {
        let (processor, collector) = makeProcessor()
        let frameAt = Date()
        processor.process(card(.accurate), frameAt: frameAt)
        processor.lateAccurate(card(.accurate), frameAt: frameAt, now: frameAt.addingTimeInterval(11))
        XCTAssertEqual(collector.offers.count, 1)
    }

    func testStuckAlertFiresOncePerEpisodeAndRearms() {
        let (processor, collector) = makeProcessor()
        processor.reportStuck(stuckFor: nil)
        processor.reportStuck(stuckFor: processor.stuckAlertAfter - 1)
        XCTAssertEqual(collector.stuck, 0)
        processor.reportStuck(stuckFor: processor.stuckAlertAfter)
        processor.reportStuck(stuckFor: processor.stuckAlertAfter + 40)
        XCTAssertEqual(collector.stuck, 1)
        processor.reportStuck(stuckFor: nil)                       // voltou
        processor.reportStuck(stuckFor: processor.stuckAlertAfter + 1)
        XCTAssertEqual(collector.stuck, 2)
    }
}
