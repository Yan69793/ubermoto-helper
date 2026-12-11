import CoreVideo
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
        // Achado M1 da 3ª revisão: oferta perdida por lentidão do preciso avisa o motorista na hora.
        XCTAssertEqual(collector.stuck, 1)
    }

    /// Preciso atrasado dentro da validade avisa a oferta e não dispara "Leitura travada".
    func testLateAccurateInTimeDoesNotAlertStuck() {
        let (processor, collector) = makeProcessor()
        let frameAt = Date()
        processor.lateAccurate(card(.accurate), frameAt: frameAt, now: frameAt.addingTimeInterval(processor.lateResultMaxAge))
        XCTAssertEqual(collector.offers.count, 1)
        XCTAssertEqual(collector.stuck, 0)
    }

    /// Leitura atrasada e leitura normal do mesmo cartão não viram dois avisos.
    func testLateAccurateDoesNotDuplicateAnAlert() {
        let (processor, collector) = makeProcessor()
        let frameAt = Date()
        processor.process(card(.accurate), frameAt: frameAt)
        processor.lateAccurate(card(.accurate), frameAt: frameAt, now: frameAt.addingTimeInterval(11))
        XCTAssertEqual(collector.offers.count, 1)
    }

    // MARK: Fila de quadros com leitor falso (achado M2 da 3ª revisão)

    private final class FakeReader: @unchecked Sendable {
        private let lock = NSLock()
        private var _calls = 0
        private var _unavailable = true
        private var _script: [() throws -> OCRService.Reading] = []
        var calls: Int { lock.withLock { _calls } }
        var unavailable: Bool {
            get { lock.withLock { _unavailable } }
            set { lock.withLock { _unavailable = newValue } }
        }
        func push(_ step: @escaping () throws -> OCRService.Reading) { lock.withLock { _script.append(step) } }
        func read() throws -> OCRService.Reading {
            lock.lock()
            _calls += 1
            let step = _script.isEmpty ? nil : _script.removeFirst()
            lock.unlock()
            if let step { return try step() }
            return OCRService.Reading(lines: [], minNumberConfidence: nil, level: .accurate)
        }
    }

    private func frame() -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 32, 32, kCVPixelFormatType_32BGRA, nil, &pb)
        return pb!
    }

    private func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
        let limit = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > limit { return false }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return true
    }

    private func pipeline(_ reader: FakeReader) -> (FrameProcessor, Collector) {
        let (processor, collector) = makeProcessor()
        processor.readFrame = { _, _ in try reader.read() }
        processor.accurateUnavailable = { reader.unavailable }
        processor.degradedSeconds = { nil }
        processor.retryInterval = 0.1
        return (processor, collector)
    }

    /// Cartão que só passou pelo modo rápido (preciso preso) é relido pelo preciso quando ele volta,
    /// mesmo sem quadro novo. Antes o quadro era consumido e a oferta se perdia com a tela parada.
    func testShadowReadFrameIsRetriedWhenAccurateReturns() {
        let reader = FakeReader()
        var shadow = card(.fast); shadow.fallback = .accurateStuck
        reader.push { shadow }
        reader.push { self.card(.accurate) }
        let (processor, collector) = pipeline(reader)
        processor.ingest(frame())
        XCTAssertTrue(waitFor(5) { reader.calls == 1 })
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(reader.calls, 1, "não pode reler enquanto o preciso está indisponível")
        XCTAssertTrue(collector.offers.isEmpty)
        reader.unavailable = false
        XCTAssertTrue(waitFor(5) { collector.offers.count == 1 })
        XCTAssertEqual(reader.calls, 2)
    }

    /// Mesmo caso com o aquecimento: a leitura adiada não perde o quadro.
    func testWarmingUpFrameIsRetried() {
        let reader = FakeReader()
        reader.push { throw OCRService.OCRError.warmingUp }
        reader.push { self.card(.accurate) }
        let (processor, collector) = pipeline(reader)
        processor.ingest(frame())
        XCTAssertTrue(waitFor(5) { reader.calls == 1 })
        reader.unavailable = false
        XCTAssertTrue(waitFor(5) { collector.offers.count == 1 })
    }

    /// Quadro em espera que passa da idade útil é descartado, sem reler e sem avisar oferta velha.
    func testRetriedFrameExpires() {
        let reader = FakeReader()
        var shadow = card(.fast); shadow.fallback = .accurateStuck
        reader.push { shadow }
        let (processor, collector) = pipeline(reader)
        processor.lateResultMaxAge = 0.5
        processor.ingest(frame())
        XCTAssertTrue(waitFor(5) { collector.events.contains(.ocrFallback("quadro em espera descartado por idade")) })
        reader.unavailable = false
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(reader.calls, 1)
        XCTAssertTrue(collector.offers.isEmpty)
    }

    /// Prova da outra ponta: leitura pelo modo rápido por tela vazia no preciso não fica relendo.
    func testFastAfterEmptyIsNotRetried() {
        let reader = FakeReader()
        var fast = card(.fast); fast.fallback = .empty
        reader.push { fast }
        let (processor, collector) = pipeline(reader)
        reader.unavailable = false
        processor.ingest(frame())
        XCTAssertTrue(waitFor(5) { reader.calls == 1 })
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(reader.calls, 1)
        XCTAssertTrue(collector.offers.isEmpty)
    }

    /// Com a tela parada não chega quadro, e mesmo assim o alerta de leitor travado sai pelo relógio.
    func testStuckAlertFiresWithoutNewFrames() {
        let reader = FakeReader()
        var shadow = card(.fast); shadow.fallback = .accurateStuck
        reader.push { shadow }
        let (processor, collector) = pipeline(reader)
        let start = Date()
        processor.degradedSeconds = { Date().timeIntervalSince(start) }
        processor.stuckAlertAfter = 0.6
        processor.ingest(frame())
        XCTAssertTrue(waitFor(5) { collector.stuck == 1 })
        XCTAssertEqual(reader.calls, 1, "o alerta não depende de nova leitura")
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
