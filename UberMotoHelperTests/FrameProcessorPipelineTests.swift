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
        let processor = FrameProcessor(qos: .userInteractive)      // a mesma do teste que espera por ele
        let collector = Collector()
        processor.onOffer = { collector.add($0) }
        processor.onMetric = { collector.add($0) }
        processor.onDebugText = { collector.add($0) }
        processor.onOCRStuck = { collector.addStuck() }
        return (processor, collector)
    }

    /// Outro cartão válido: mesma razão de R$1,63/km com viagem maior (5,3 km no total).
    private func otherCard() -> OCRService.Reading {
        var lines = OfferParserTests.realUberMotoCard
        lines[lines.firstIndex(of: "R$ 7,02")!] = "R$ 8,64"
        lines[lines.firstIndex(of: "9 minutos • 3.2 km")!] = "9 minutos • 4.2 km"
        return OCRService.Reading(lines: lines, minNumberConfidence: 0.9, level: .accurate)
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

    private func card(button: String?) -> OCRService.Reading {
        let lines = OfferParserTests.realUberMotoCard.filter { $0 != "Tenho interesse" } + (button.map { [$0] } ?? [])
        return OCRService.Reading(lines: lines, minNumberConfidence: 0.9, level: .accurate)
    }

    /// Botões lidos em sequência, um por segundo. Devolve se cada aviso que saiu era de oferta que voltou.
    /// "os dois" = quadro no meio da troca de cartão.
    private func alerts(_ buttons: [String?], step: TimeInterval = 1) -> [Bool] {
        let (processor, collector) = makeProcessor()
        let start = Date()
        for (index, button) in buttons.enumerated() {
            let at = start.addingTimeInterval(Double(index) * step)
            var reading = card(button: button)
            if button == "os dois" {
                reading = .init(lines: card(button: "Tenho interesse").lines + ["Aceitar"], minNumberConfidence: 0.9, level: .accurate)
            }
            processor.process(reading, frameAt: at, now: at)
        }
        return collector.offers.map(\.isReoffer)
    }

    /// Visto na tela em 23/12/2026: a corrida do Radar volta como "Exclusivo" em menos de um minuto.
    func testRadarOfferAlertsAgainWhenItTurnsIntoAccept() {
        XCTAssertEqual(alerts(["Tenho interesse", "Tenho interesse", "Aceitar"]), [false, true])
        XCTAssertEqual(alerts(["Tenho interesse", nil, "Aceitar"]), [false, true], "um quadro sem botão no meio não atrapalha")
        XCTAssertEqual(alerts([nil, "Tenho interesse", "Aceitar"]), [false, true])
    }

    /// Outra ponta: o que não pode avisar em dobro.
    func testAcceptButtonAlertsOnlyOnce() {
        XCTAssertEqual(alerts(["Aceitar", "Aceitar"]), [false])
        XCTAssertEqual(alerts(["Tenho interesse", "Aceitar", "Aceitar", "Tenho interesse", "Aceitar"]), [false, true])
        XCTAssertEqual(alerts(["Aceitar", "Tenho interesse", "Aceitar"]), [false])
        XCTAssertEqual(alerts([nil, "Aceitar"]), [false], "botão não lido na primeira vez não prova que mudou")
        XCTAssertEqual(alerts(["Tenho interesse", "Aceitar pedido"]), [false])
        XCTAssertEqual(alerts(["os dois", "Aceitar"]), [false], "o botão do Radar era do cartão que saía")
        XCTAssertEqual(alerts(["Tenho interesse", "os dois", "Aceitar"]), [false, true])
        // O segundo aviso recomeça a janela: 40 s depois dele o mesmo cartão segue calado.
        XCTAssertEqual(alerts(["Tenho interesse", "Aceitar", "Aceitar"], step: 40), [false, true])
    }

    /// Desistiu no X, a Uber mandou a mesma de novo em menos de um minuto: avisa, e como a mesma oferta (30/12/2026).
    func testOfferThatLeftAndCameBackAlertsAgain() {
        let (processor, collector) = makeProcessor()
        let start = Date()
        let map = OCRService.Reading(lines: ["Fique offline", "Procurando viagens"], minNumberConfidence: nil, level: .accurate)
        let half = OCRService.Reading(lines: ["Moto", "R$ 7,02"], minNumberConfidence: 0.9, level: .accurate)
        for (index, reading) in [card(.accurate), half, half, card(.accurate), map, map, card(.accurate), card(.accurate)].enumerated() {
            let at = start.addingTimeInterval(Double(index) * 4)
            processor.process(reading, frameAt: at, now: at)
        }
        XCTAssertEqual(collector.offers.map(\.isReoffer), [false, true])
        XCTAssertTrue(collector.events.contains(.ride("mesma oferta voltou depois de sair da tela, avisada de novo")))
    }

    /// Quadro atrasado com "Aceitar" não avisa por cima de uma oferta mais nova.
    func testLateFrameDoesNotReoffer() {
        let (processor, collector) = makeProcessor()
        let start = Date()
        processor.process(card(button: "Tenho interesse"), frameAt: start)
        processor.process(otherCard(), frameAt: start.addingTimeInterval(5))
        processor.process(card(button: "Aceitar"), frameAt: start.addingTimeInterval(2))
        XCTAssertEqual(collector.offers.map(\.isReoffer), [false, false])
    }

    /// O modo rápido continua em sombra e não gasta a troca de botão.
    func testFastReadingDoesNotTurnTheButton() {
        let (processor, collector) = makeProcessor()
        processor.process(card(button: "Tenho interesse"), frameAt: Date())
        let accept = card(button: "Aceitar")
        processor.process(.init(lines: accept.lines, minNumberConfidence: 0.9, level: .fast), frameAt: Date())
        XCTAssertEqual(collector.offers.count, 1)
        processor.process(accept, frameAt: Date())
        XCTAssertEqual(collector.offers.map(\.isReoffer), [false, true])
    }

    /// Lalamove: a lista só alimenta o Monitor. O pedido aberto avisa uma vez, mesmo com a busca encolhendo na rua.
    func testLalamoveListNeverAlertsAndDetailAlertsOnce() {
        let (processor, collector) = makeProcessor()
        let lists = Screens()
        processor.onScreen = { lists.add($0) }
        func read(_ lines: [String]) {
            processor.process(OCRService.Reading(lines: lines, minNumberConfidence: 0.9, level: .accurate), frameAt: Date())
        }
        read(LalamoveParserTests.list)
        XCTAssertTrue(collector.offers.isEmpty)
        XCTAssertTrue(collector.events.contains(.rejection("lista da Lalamove")))
        XCTAssertEqual(lists.all.last?.lalamoveCards.map(\.fare), [11.74, 10.73])

        read(LalamoveParserTests.detail)
        read(LalamoveParserTests.detail.map { $0.replacingOccurrences(of: "~3 km", with: "~2 km") })
        XCTAssertEqual(collector.offers.count, 1)
        XCTAssertEqual(collector.offers.first?.offer.isLalamove, true)
    }

    /// Pedido aberto por minutos é um aviso só. Na Uber, a janela de 60 s continua contada da primeira leitura.
    func testOpenLalamoveOrderKeepsOneAlert() {
        for (lines, expected) in [(LalamoveParserTests.detail, 1), (OfferParserTests.realUberMotoCard, 2)] {
            let (processor, collector) = makeProcessor()
            let start = Date()
            for seconds in [0.0, 40, 80, 100] {
                let at = start.addingTimeInterval(seconds)
                processor.process(OCRService.Reading(lines: lines, minNumberConfidence: 0.9, level: .accurate), frameAt: at, now: at)
            }
            XCTAssertEqual(collector.offers.count, expected)
        }
    }

    private final class Screens: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [FrameProcessor.Screen] = []
        func add(_ s: FrameProcessor.Screen) { lock.withLock { items.append(s) } }
        var all: [FrameProcessor.Screen] { lock.withLock { items } }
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

    private func frame(luma: Int32 = 0) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 32, 32, kCVPixelFormatType_32BGRA, nil, &pb)
        // Memória preenchida: sem isto a comparação entre dois quadros dependeria do que sobrou na memória.
        CVPixelBufferLockBaseAddress(pb!, [])
        memset(CVPixelBufferGetBaseAddress(pb!)!, luma, CVPixelBufferGetDataSize(pb!))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        return pb!
    }

    /// Teto das esperas que têm de dar certo. Só custa tempo quando falha: 5 s não bastavam na máquina lenta do CI.
    private static let patience: TimeInterval = 30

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
        // Intervalo mínimo curto: as esperas de "não releu" abaixo (0,4 s e mais) ficam bem acima dele,
        // então provam a regra e não o intervalo mínimo de 1,5 s da produção.
        processor.minInterval = 0.05
        processor.forceInterval = 0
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
        XCTAssertTrue(waitFor(Self.patience) { reader.calls == 1 })
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(reader.calls, 1, "não pode reler enquanto o preciso está indisponível")
        XCTAssertTrue(collector.offers.isEmpty)
        reader.unavailable = false
        XCTAssertTrue(waitFor(Self.patience) { collector.offers.count == 1 })
        XCTAssertEqual(reader.calls, 2)
    }

    /// Mesmo caso com o aquecimento: a leitura adiada não perde o quadro.
    func testWarmingUpFrameIsRetried() {
        let reader = FakeReader()
        reader.push { throw OCRService.OCRError.warmingUp }
        reader.push { self.card(.accurate) }
        let (processor, collector) = pipeline(reader)
        processor.ingest(frame())
        XCTAssertTrue(waitFor(Self.patience) { reader.calls == 1 })
        reader.unavailable = false
        XCTAssertTrue(waitFor(Self.patience) { collector.offers.count == 1 })
    }

    /// Quadro em espera que passa da idade útil é descartado, sem reler e sem avisar oferta velha.
    func testRetriedFrameExpires() {
        let reader = FakeReader()
        var shadow = card(.fast); shadow.fallback = .accurateStuck
        reader.push { shadow }
        let (processor, collector) = pipeline(reader)
        // Idade útil larga até o quadro entrar na espera, e só então curta. Assim o teste não depende de
        // quanto o runner demora entre o ingest e a volta do quadro para a fila (falhou no run 48689565060
        // com 0,5 s fixo).
        processor.lateResultMaxAge = 60
        processor.ingest(frame())
        XCTAssertTrue(waitFor(Self.patience) { reader.calls == 1 })
        Thread.sleep(forTimeInterval: 0.3)
        processor.lateResultMaxAge = 0.01
        XCTAssertTrue(waitFor(Self.patience) { collector.events.contains(.ocrFallback("quadro em espera descartado por idade")) })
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
        XCTAssertTrue(waitFor(Self.patience) { reader.calls == 1 })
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
        // Menos que os 20 s padrão: com mais, o teste passaria mesmo se o prazo curto fosse ignorado.
        XCTAssertTrue(waitFor(15) { collector.stuck == 1 })
        XCTAssertEqual(reader.calls, 1, "o alerta não depende de nova leitura")
    }

    /// Achado Alto da 4ª revisão: quadro novo lido na hora apaga o quadro antigo em espera, e o antigo
    /// nunca vira aviso depois do novo. A espera relê a cada 0,3 s, então sem a regra o quadro antigo
    /// seria relido dentro da janela olhada (achado Médio B da 5ª revisão).
    func testNewFrameSupersedesWaitingRetry() {
        let reader = FakeReader()
        var shadow = card(.fast); shadow.fallback = .accurateStuck
        reader.push { shadow }                    // quadro A: só o rápido leu, entra na espera
        reader.push { self.otherCard() }          // quadro B: lido direto pelo preciso
        reader.push { self.card(.accurate) }      // só seria usado se A fosse relido
        let (processor, collector) = pipeline(reader)
        processor.retryInterval = 0.3
        processor.ingest(frame())
        XCTAssertTrue(waitFor(Self.patience) { reader.calls == 1 })
        Thread.sleep(forTimeInterval: 0.2)        // A na espera; preciso ainda indisponível
        processor.ingest(frame())                 // B chega e é lido na hora
        XCTAssertTrue(waitFor(Self.patience) { reader.calls == 2 })
        // A oferta de B sai depois da leitura, na fila do OCR (qos utility). Com o runner carregado isso
        // passou de 1 s em 12/12/2026 e o teste falhou sem bug: espera a entrega em vez de dormir fixo.
        XCTAssertTrue(waitFor(Self.patience) { collector.offers.count == 1 }, "a oferta de B tem de sair")
        reader.unavailable = false                // agora a espera de A poderia reler
        Thread.sleep(forTimeInterval: 1.0)        // mais de três ciclos da espera
        XCTAssertEqual(reader.calls, 2, "o quadro antigo em espera não pode ser relido")
        XCTAssertEqual(collector.offers.map(\.offer.fare), [8.64])
    }

    // MARK: Último quadro (relatório de 16/12/2026)

    /// Quadro quase igual ao lido, e depois nada: ele é lido na vez do forçado. Antes sumia.
    func testAlmostEqualLastFrameIsReadWhenForcedIsDue() {
        let reader = FakeReader()
        reader.push { self.card(.accurate) }
        reader.push { self.otherCard() }
        let (processor, collector) = pipeline(reader)
        reader.unavailable = false
        processor.forceInterval = 1.0
        let start = Date()
        processor.ingest(frame())
        XCTAssertTrue(waitFor(Self.patience) { collector.offers.count == 1 })
        processor.ingest(frame())                                  // assinatura igual: não muda o suficiente
        XCTAssertTrue(waitFor(Self.patience) { collector.offers.count == 2 })
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.95, "não pode furar o intervalo do forçado")
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(reader.calls, 2, "sem quadro novo não há leitura a mais")
    }

    /// Quadro quase igual que chega durante uma leitura que o preciso não fez, e que também só o rápido lê: ele volta
    /// para a espera e a oferta sai quando o preciso volta.
    func testHeldFrameDuringShadowReadStillDelivers() {
        let reader = FakeReader()
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        reader.push {
            entered.signal()
            gate.wait()
            var shadow = self.card(.fast); shadow.fallback = .accurateStuck
            return shadow
        }
        reader.push { var shadow = self.card(.fast); shadow.fallback = .accurateStuck; return shadow }
        reader.push { self.card(.accurate) }
        let (processor, collector) = pipeline(reader)
        processor.forceInterval = 2.0
        processor.ingest(frame())
        XCTAssertEqual(entered.wait(timeout: .now() + Self.patience), .success)
        processor.ingest(frame())
        gate.signal()
        XCTAssertTrue(waitFor(Self.patience) { reader.calls == 2 }, "o quadro guardado tem de ser lido")
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertTrue(collector.offers.isEmpty, "o rápido não avisa")
        XCTAssertEqual(reader.calls, 2, "não relê com o preciso preso")
        reader.unavailable = false
        XCTAssertTrue(waitFor(Self.patience) { collector.offers.count == 1 })
        XCTAssertEqual(reader.calls, 3)
    }

    /// A cópia tem os mesmos pixels e não muda quando o sistema reaproveita o original. Largura ímpar, como a captura.
    func testOwnCopyIsEqualAndIndependent() throws {
        for format in [kCVPixelFormatType_32BGRA, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange] {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 589, 1277, format, nil, &made)
            let source = try XCTUnwrap(made)
            /// Percorre só os bytes de pixel, em todos os planos, sem o padding da linha.
            func eachRow(_ buffer: CVPixelBuffer, _ body: (_ plane: Int, _ row: Int, UnsafeMutableRawBufferPointer) -> Void) {
                let planar = CVPixelBufferIsPlanar(buffer)
                CVPixelBufferLockBaseAddress(buffer, [])
                for plane in 0..<max(1, CVPixelBufferGetPlaneCount(buffer)) {
                    let base = (planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, plane) : CVPixelBufferGetBaseAddress(buffer))!
                    let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) : CVPixelBufferGetBytesPerRow(buffer)
                    let rows = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
                    let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
                    let bytes = width * (planar ? plane + 1 : 4)          // Y tem 1 byte por pixel, CbCr tem 2
                    for row in 0..<rows { body(plane, row, .init(start: base + row * stride, count: bytes)) }
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
            }
            func fill(_ offset: Int) {
                eachRow(source) { plane, row, line in
                    for column in line.indices { line[column] = UInt8((column * 7 + row * 3 + plane * 101 + offset) % 251) }
                }
            }
            func pixels(_ buffer: CVPixelBuffer) -> Data {
                var out = Data()
                eachRow(buffer) { _, _, line in out.append(contentsOf: line) }
                return out
            }
            fill(0)
            let expected = pixels(source)
            let copy = try XCTUnwrap(FrameProcessor.ownCopy(source))
            XCTAssertFalse(copy === source, "tem de ser outro buffer")
            XCTAssertEqual(CVPixelBufferGetPixelFormatType(copy), format)
            XCTAssertTrue(pixels(copy) == expected, "todos os planos, byte a byte")
            fill(90)
            XCTAssertFalse(pixels(source) == expected)
            XCTAssertTrue(pixels(copy) == expected, "o original mudou e a cópia não")
        }
    }

    /// Quadro que mudou de verdade não espera a vez do quase igual.
    func testChangedFrameDoesNotWaitForHeldOne() {
        let reader = FakeReader()
        reader.push { self.card(.accurate) }
        reader.push { self.otherCard() }
        let (processor, collector) = pipeline(reader)
        reader.unavailable = false
        processor.forceInterval = 30
        processor.minInterval = 0.4
        processor.ingest(frame())
        XCTAssertTrue(waitFor(Self.patience) { collector.offers.count == 1 })
        processor.ingest(frame())                                  // guardado por até 30 s
        processor.ingest(frame(luma: 255))                         // mudou: vale o intervalo mínimo
        XCTAssertTrue(waitFor(10) { collector.offers.count == 2 })
    }

    /// Resultado de uma leitura que estava em voo quando veio o reset (Parar) não avisa nem alerta.
    func testInFlightReadAfterResetIsDropped() {
        let reader = FakeReader()
        let (processor, collector) = pipeline(reader)
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        processor.onRunFinished = { finished.signal() }
        processor.degradedSeconds = { .infinity }
        processor.readFrame = { _, _ in
            entered.signal()
            gate.wait()
            return self.card(.accurate)
        }
        processor.ingest(frame())
        XCTAssertEqual(entered.wait(timeout: .now() + Self.patience), .success)   // a leitura já está em voo
        processor.reset()
        gate.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + Self.patience), .success)  // runOCR tratou o resultado e limpou
        XCTAssertTrue(collector.offers.isEmpty)
        XCTAssertEqual(collector.stuck, 0)
    }

    // MARK: Sessão encerrada no meio da leitura (revisão do 09d701d)

    /// Dispara uma vez, de qualquer fila.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ body: () -> Void) {
            let first = lock.withLock { () -> Bool in defer { done = true }; return !done }
            if first { body() }
        }
    }

    private struct ReadFailure: Error {}

    /// O Parar pode chegar depois da conferência de sessão do runOCR e antes do aviso. A conferência tem
    /// de valer no mesmo bloco que decide avisar: sem isso, a oferta da sessão encerrada sai.
    func testResetBetweenSessionCheckAndDeliveryDropsOffer() {
        let reader = FakeReader()
        reader.push { self.card(.accurate) }
        let (processor, collector) = pipeline(reader)
        let once = Once()
        // onDebugText roda dentro de process, depois do isLive do runOCR e antes da deduplicação.
        processor.onDebugText = { _ in once.run { processor.reset() } }
        let finished = DispatchSemaphore(value: 0)
        processor.onRunFinished = { finished.signal() }
        processor.ingest(frame())
        XCTAssertEqual(finished.wait(timeout: .now() + Self.patience), .success)  // runOCR tratou o resultado e limpou
        XCTAssertEqual(reader.calls, 1)
        XCTAssertTrue(collector.offers.isEmpty, "oferta de sessão encerrada não pode avisar")
        XCTAssertFalse(collector.events.contains { if case .consensus = $0 { return true } else { return false } },
                       "leitura de sessão encerrada não entra no consenso da sessão nova")
    }

    /// Mesmo vão para o alerta: "Leitura travada" da sessão encerrada não sai.
    func testResetBetweenSessionCheckAndStuckAlertIsSilent() {
        let reader = FakeReader()
        let (processor, collector) = pipeline(reader)
        let once = Once()
        // degradedSeconds é lido depois do isLive do runOCR e antes do reportStuck.
        processor.degradedSeconds = { once.run { processor.reset() }; return .infinity }
        let finished = DispatchSemaphore(value: 0)
        processor.onRunFinished = { finished.signal() }
        processor.ingest(frame())
        XCTAssertEqual(finished.wait(timeout: .now() + Self.patience), .success)  // runOCR tratou o resultado e limpou
        XCTAssertEqual(reader.calls, 1)
        XCTAssertEqual(collector.stuck, 0)
    }

    /// Preciso atrasado que encontra o Parar no meio do caminho não avisa.
    func testLateAccurateResetMidDeliveryIsDropped() {
        let (processor, collector) = makeProcessor()
        let once = Once()
        processor.onDebugText = { _ in once.run { processor.reset() } }
        processor.lateAccurate(card(.accurate), frameAt: Date(), epoch: 0)
        XCTAssertTrue(collector.offers.isEmpty)
    }

    /// Motorista abriu o app (pausa) enquanto a leitura estava em voo: não avisa nem alerta.
    func testInFlightReadWhilePausedIsDropped() {
        let reader = FakeReader()
        let (processor, collector) = pipeline(reader)
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        processor.onRunFinished = { finished.signal() }
        processor.degradedSeconds = { .infinity }
        processor.readFrame = { _, _ in
            entered.signal()
            gate.wait()
            return self.card(.accurate)
        }
        processor.ingest(frame())
        XCTAssertEqual(entered.wait(timeout: .now() + Self.patience), .success)   // a leitura já está em voo
        processor.setPaused(true)
        gate.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + Self.patience), .success)  // runOCR tratou o resultado e limpou
        XCTAssertTrue(collector.offers.isEmpty)
        XCTAssertEqual(collector.stuck, 0)
    }

    /// Leitura que falha depois do Parar não conta falha nem dispara "Leitura travada".
    func testFailedReadAfterResetDoesNotAlert() {
        let reader = FakeReader()
        let (processor, collector) = pipeline(reader)
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        processor.onRunFinished = { finished.signal() }
        processor.degradedSeconds = { .infinity }
        processor.readFrame = { _, _ in
            entered.signal()
            gate.wait()
            throw ReadFailure()
        }
        processor.ingest(frame())
        XCTAssertEqual(entered.wait(timeout: .now() + Self.patience), .success)   // a leitura já está em voo
        processor.reset()
        gate.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + Self.patience), .success)  // runOCR tratou o resultado e limpou
        XCTAssertEqual(collector.stuck, 0)
        XCTAssertFalse(collector.events.contains(.ocrFailure))
    }

    /// Achado da revisão do CodeRabbit: a volta do leitor com o app pausado ainda rearma o alerta da mesma
    /// sessão, senão a degradação seguinte, depois de voltar ao Uber, sairia sem aviso. Pausado não alerta.
    func testRecoveryWhilePausedRearmsStuckAlert() {
        let (processor, collector) = makeProcessor()
        processor.reportStuck(stuckFor: .infinity, epoch: 0)
        XCTAssertEqual(collector.stuck, 1)
        processor.setPaused(true)
        processor.reportStuck(stuckFor: nil, epoch: 0)                // leitor voltou com o app na frente
        processor.reportStuck(stuckFor: .infinity, epoch: 0)          // pausado: não alerta
        XCTAssertEqual(collector.stuck, 1)
        processor.setPaused(false)
        processor.reportStuck(stuckFor: .infinity, epoch: 0)
        XCTAssertEqual(collector.stuck, 2, "episódio novo depois da volta precisa avisar")
        // Sessão encerrada não rearma nem alerta a sessão nova.
        processor.reset()
        processor.reportStuck(stuckFor: .infinity, epoch: 1)
        processor.reportStuck(stuckFor: nil, epoch: 0)
        processor.reportStuck(stuckFor: .infinity, epoch: 1)
        XCTAssertEqual(collector.stuck, 3)
    }

    private final class Degraded: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: TimeInterval?
        var value: TimeInterval? {
            get { lock.withLock { _value } }
            set { lock.withLock { _value = newValue } }
        }
    }

    /// Prepara a verificação por relógio: leitura falha com o leitor ainda saudável, então nada alerta na
    /// hora e o timer fica armado para `stuckAlertAfter + 0,5 s`.
    private func armedStuckCheck() -> (FrameProcessor, Collector, Degraded) {
        let reader = FakeReader()
        reader.push { throw ReadFailure() }
        let (processor, collector) = pipeline(reader)
        let degraded = Degraded()
        processor.degradedSeconds = { degraded.value }
        processor.stuckAlertAfter = 0.3
        let finished = DispatchSemaphore(value: 0)
        processor.onRunFinished = { finished.signal() }
        processor.ingest(frame())
        XCTAssertEqual(finished.wait(timeout: .now() + Self.patience), .success)
        return (processor, collector, degraded)
    }

    /// Achado do CodeRabbit: a verificação que vence com o app na frente não alerta, mas também não se
    /// perde. Ao voltar para o Uber com o leitor ainda travado e a tela parada, o aviso sai.
    func testStuckCheckDuringPauseAlertsAfterResume() {
        let (processor, collector, degraded) = armedStuckCheck()
        processor.setPaused(true)
        degraded.value = .infinity
        Thread.sleep(forTimeInterval: 1.2)                      // o timer (0,8 s) venceu pausado
        XCTAssertEqual(collector.stuck, 0, "pausado não alerta")
        processor.setPaused(false)                              // sem quadro novo
        XCTAssertTrue(waitFor(Self.patience) { collector.stuck == 1 }, "episódio em curso tem de avisar depois da volta")
    }

    /// O Parar desarma a verificação adiada: sem alerta com o monitor parado.
    func testDeferredStuckCheckIsDroppedByReset() {
        let (processor, collector, degraded) = armedStuckCheck()
        processor.setPaused(true)
        degraded.value = .infinity
        Thread.sleep(forTimeInterval: 1.2)
        processor.reset()
        processor.setPaused(false)
        Thread.sleep(forTimeInterval: 1.5)                      // bem acima do novo prazo de 0,5 s
        XCTAssertEqual(collector.stuck, 0)
    }

    /// Achado do CodeRabbit: leitura adiada (aquecimento) que volta depois do Parar não arma verificação
    /// de leitura travada na sessão seguinte. Antes o timer levava a sessão nova e alertava com o monitor parado.
    func testRunFinishingAfterResetDoesNotArmStuckCheck() {
        let reader = FakeReader()
        let (processor, collector) = pipeline(reader)
        processor.degradedSeconds = { .infinity }
        processor.stuckAlertAfter = 0.3
        let gate = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        processor.onRunFinished = { finished.signal() }
        processor.readFrame = { _, _ in
            entered.signal()
            gate.wait()
            throw OCRService.OCRError.warmingUp
        }
        processor.ingest(frame())
        XCTAssertEqual(entered.wait(timeout: .now() + Self.patience), .success)
        processor.reset()
        gate.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + Self.patience), .success)
        Thread.sleep(forTimeInterval: 1.5)                      // bem acima do prazo do timer (0,8 s)
        XCTAssertEqual(collector.stuck, 0)
    }

    /// Leitura atrasada de um quadro mais velho que uma oferta já avisada não troca o aviso.
    func testLateResultOlderThanDeliveredOfferIsNotAlerted() {
        let (processor, collector) = makeProcessor()
        let old = Date()
        processor.process(otherCard(), frameAt: old.addingTimeInterval(5))
        processor.lateAccurate(card(.accurate), frameAt: old, now: old.addingTimeInterval(12))
        XCTAssertEqual(collector.offers.map(\.offer.fare), [8.64])
        XCTAssertTrue(collector.events.contains(.ocrFallback("oferta de quadro anterior a outra já avisada")))
    }

    /// Preciso atrasado e velho num quadro SEM oferta (mapa, tela inicial) não manda "Leitura travada".
    func testLateTooOldWithoutOfferDoesNotAlert() {
        let (processor, collector) = makeProcessor()
        let frameAt = Date()
        let map = OCRService.Reading(lines: ["Bairro do Mapa", "14:11", "Você está online"],
                                     minNumberConfidence: nil, level: .accurate)
        processor.lateAccurate(map, frameAt: frameAt, now: frameAt.addingTimeInterval(processor.lateResultMaxAge + 1))
        XCTAssertEqual(collector.stuck, 0)
    }

    /// Depois do reset (Parar ou Iniciar), resultado atrasado da sessão anterior é ignorado.
    func testLateResultFromPreviousSessionIsIgnored() {
        let reader = FakeReader()
        let (processor, collector) = pipeline(reader)
        let lateGate = DispatchSemaphore(value: 0)
        let delivered = DispatchSemaphore(value: 0)
        processor.readFrame = { _, onLate in
            DispatchQueue.global().async {
                lateGate.wait()
                onLate(self.card(.accurate))
                delivered.signal()
            }
            var r = self.card(.fast); r.fallback = .timeout
            return r
        }
        processor.ingest(frame())
        Thread.sleep(forTimeInterval: 0.3)
        processor.reset()
        lateGate.signal()
        XCTAssertEqual(delivered.wait(timeout: .now() + Self.patience), .success)
        XCTAssertTrue(collector.offers.isEmpty)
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
