import CoreVideo
import UIKit
import XCTest
@testable import UberMotoHelper

/// Limite de pedidos ao Vision, prazo, reserva no modo rápido e aquecimento. O trabalho do Vision é trocado
/// por um bloco de teste via `work`, menos nos dois testes marcados "Vision real".
///
/// O estado do `OCRService` é estático. Cada teste começa só depois de não haver NENHUM pedido em voo
/// (`inFlightCount == 0`), o que cobre vaga presa por pedido abandonado de qualquer nível, e nenhum
/// aquecimento em curso. Sem isso o resultado dependia da ordem dos testes (run 48659409028).
final class OCRServiceTests: XCTestCase {

    private func blankBuffer() -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &pb)
        // O sistema não zera a memória: sem isto podia sobrar pedaço do cartão desenhado por outro teste e o Vision lia texto.
        CVPixelBufferLockBaseAddress(pb!, [])
        memset(CVPixelBufferGetBaseAddress(pb!)!, 0, CVPixelBufferGetBytesPerRow(pb!) * CVPixelBufferGetHeight(pb!))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        return pb!
    }

    private func reading(_ level: OCRService.Level = .fast) -> OCRService.Reading {
        OCRService.Reading(lines: ["x"], minNumberConfidence: nil, level: level)
    }

    private func options(_ timeout: TimeInterval) -> OCRService.Options {
        var options = OCRService.Options(); options.timeout = timeout
        return options
    }

    /// Prazo largo para o Vision real: a primeira chamada no simulador do CI levou 24,5 s.
    private var slowVision: OCRService.Options { options(120) }

    private func waitUntilIdle(_ seconds: TimeInterval = 150, file: StaticString = #filePath, line: UInt = #line) {
        let limit = Date().addingTimeInterval(seconds)
        while OCRService.inFlightCount > 0 || OCRService.isWarmingUp, Date() < limit {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertFalse(OCRService.isWarmingUp, "aquecimento não terminou", file: file, line: line)
        XCTAssertEqual(OCRService.inFlightCount, 0, "pedido ao Vision não voltou", file: file, line: line)
        XCTAssertEqual(OCRService.stuckAccurateCount, 0, file: file, line: line)
        XCTAssertNil(OCRService.degradedSeconds(), file: file, line: line)
    }

    override func setUp() {
        super.setUp()
        waitUntilIdle()
    }

    override func tearDown() {
        waitUntilIdle()
        super.tearDown()
    }

    // MARK: Limite de vagas

    func testNeverMoreThanTwoInFlight() {
        let pb = blankBuffer()
        let lock = NSLock()
        var current = 0, peak = 0, finished = 0
        let group = DispatchGroup()
        let opts = options(20)
        for _ in 0..<6 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                let result = try? OCRService.attempt(pb, level: .fast, options: opts) {
                    lock.withLock { current += 1; peak = max(peak, current) }
                    Thread.sleep(forTimeInterval: 0.2)
                    lock.withLock { current -= 1 }
                    return OCRService.Reading(lines: ["x"], minNumberConfidence: nil, level: .fast)
                }
                if result != nil { lock.withLock { finished += 1 } }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
        XCTAssertEqual(finished, 6)
        // O que se prova é o teto. Runner lento pode nunca sobrepor dois, então o piso é 1.
        XCTAssertLessThanOrEqual(peak, OCRService.maxConcurrent)
        XCTAssertGreaterThanOrEqual(peak, 1)
    }

    /// Pedido abandonado por timeout continua ocupando a vaga até o trabalho voltar, e a vaga volta depois.
    func testTimedOutWorkKeepsSlotUntilItReturns() throws {
        let pb = blankBuffer()
        let release = DispatchSemaphore(value: 0)
        for _ in 0..<OCRService.maxConcurrent {
            XCTAssertThrowsError(try OCRService.attempt(pb, level: .fast, options: options(0.1)) {
                release.wait(); return self.reading()
            }) { XCTAssertEqual($0 as? OCRService.OCRError, .timeout) }
        }
        XCTAssertEqual(OCRService.inFlightCount, OCRService.maxConcurrent)
        XCTAssertNotNil(OCRService.degradedSeconds())
        // As duas vagas presas: o próximo estoura esperando vaga, sem chegar a rodar.
        let ran = DispatchSemaphore(value: 0)
        XCTAssertThrowsError(try OCRService.attempt(pb, level: .fast, options: options(0.1)) {
            ran.signal(); return self.reading()
        })
        XCTAssertEqual(ran.wait(timeout: .now()), .timedOut)
        for _ in 0..<OCRService.maxConcurrent { release.signal() }
        waitUntilIdle(10)
        XCTAssertEqual(try OCRService.attempt(pb, level: .fast, options: options(5)) { self.reading() }.lines, ["x"])
    }

    /// Erro também devolve a vaga.
    func testErrorReleasesSlot() throws {
        let pb = blankBuffer()
        for _ in 0..<(OCRService.maxConcurrent * 3) {
            XCTAssertThrowsError(try OCRService.attempt(pb, level: .fast, options: options(5)) {
                throw CocoaError(.featureUnsupported)
            }) { XCTAssertNotEqual($0 as? OCRService.OCRError, .timeout) }
        }
        XCTAssertEqual(OCRService.inFlightCount, 0)
    }

    // MARK: Accurate travado

    /// O teste controla quando o trabalho volta, então não depende do relógio do runner.
    func testStuckAccurateIsCountedAndCleared() throws {
        let pb = blankBuffer()
        let release = DispatchSemaphore(value: 0)
        XCTAssertThrowsError(try OCRService.attempt(pb, level: .accurate, options: options(0.1)) {
            release.wait(); return self.reading(.accurate)
        }) { XCTAssertEqual($0 as? OCRService.OCRError, .timeout) }
        XCTAssertEqual(OCRService.stuckAccurateCount, 1)
        XCTAssertNotNil(OCRService.degradedSeconds())
        release.signal()
        waitUntilIdle(10)
    }

    /// Um `.fast` abandonado sozinho prende uma vaga, mas a outra segue lendo: não é estado degradado.
    func testSingleAbandonedFastIsNotDegraded() throws {
        let pb = blankBuffer()
        let release = DispatchSemaphore(value: 0)
        XCTAssertThrowsError(try OCRService.attempt(pb, level: .fast, options: options(0.1)) {
            release.wait(); return self.reading()
        })
        XCTAssertEqual(OCRService.stuckAccurateCount, 0)
        XCTAssertEqual(OCRService.inFlightCount, 1)
        XCTAssertNil(OCRService.degradedSeconds())
        XCTAssertEqual(try OCRService.attempt(pb, level: .accurate, options: options(5)) {
            self.reading(.accurate)
        }.lines, ["x"])
        release.signal()
        waitUntilIdle(10)
    }

    /// O `.accurate` que estourou o prazo entrega o resultado por `onLate` quando volta, uma vez só.
    func testAbandonedAccurateDeliversLateResult() throws {
        let pb = blankBuffer()
        let release = DispatchSemaphore(value: 0)
        let arrived = DispatchSemaphore(value: 0)
        XCTAssertThrowsError(try OCRService.attempt(pb, level: .accurate, options: options(0.1),
                                                    work: { release.wait(); return self.reading(.accurate) },
                                                    onLate: { late in
            if late.lines == ["x"] && late.level == .accurate { arrived.signal() }
        }))
        XCTAssertEqual(arrived.wait(timeout: .now()), .timedOut, "não pode chegar antes de o trabalho voltar")
        release.signal()
        XCTAssertEqual(arrived.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(arrived.wait(timeout: .now() + 0.2), .timedOut, "chegou duas vezes")
        waitUntilIdle(10)
    }

    /// Trabalho no prazo não chama `onLate`. Erro depois do prazo também não.
    func testOnLateIsNotCalledForOnTimeOrFailedWork() throws {
        let pb = blankBuffer()
        let called = DispatchSemaphore(value: 0)
        _ = try OCRService.attempt(pb, level: .accurate, options: options(5),
                                   work: { self.reading(.accurate) }, onLate: { _ in called.signal() })
        let release = DispatchSemaphore(value: 0)
        XCTAssertThrowsError(try OCRService.attempt(pb, level: .accurate, options: options(0.1),
                                                    work: { release.wait(); throw CocoaError(.featureUnsupported) },
                                                    onLate: { _ in called.signal() }))
        release.signal()
        waitUntilIdle(10)
        XCTAssertEqual(called.wait(timeout: .now() + 0.2), .timedOut)
    }

    /// Trabalho que termina dentro do prazo devolve o resultado e não deixa marca.
    func testFinishedWorkReturnsResult() throws {
        let result = try OCRService.attempt(blankBuffer(), level: .accurate, options: options(5)) {
            self.reading(.accurate)
        }
        XCTAssertEqual(result.lines, ["x"])
        XCTAssertEqual(OCRService.stuckAccurateCount, 0)
        XCTAssertNil(OCRService.degradedSeconds())
    }

    // MARK: Aquecimento

    /// Durante o aquecimento a leitura espera e, se o prazo dela acaba antes, sai sem pedir nada ao Vision.
    func testReadWaitsForWarmUpInsteadOfPilingUp() throws {
        let release = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        XCTAssertTrue(OCRService.startWarmUp(force: true, timeout: 20) {
            started.signal(); release.wait(); return self.reading()
        })
        XCTAssertEqual(started.wait(timeout: .now() + 10), .success)
        // Segundo pedido com um em curso é recusado: não empilha a cada start().
        XCTAssertFalse(OCRService.startWarmUp(force: true, timeout: 20) { self.reading() })
        XCTAssertThrowsError(try OCRService.read(blankBuffer(), options: options(0.2))) {
            XCTAssertEqual($0 as? OCRService.OCRError, .warmingUp)
        }
        XCTAssertEqual(OCRService.inFlightCount, 1, "a leitura adiada não pode ter ido ao Vision")
        XCTAssertEqual(OCRService.stuckAccurateCount, 0)
        release.signal()
        waitUntilIdle(10)
    }

    /// Depois de iniciado uma vez, o aquecimento normal (sem `force`) não roda de novo.
    func testWarmUpRunsOncePerProcess() {
        XCTAssertTrue(OCRService.startWarmUp(force: true, timeout: 5) { self.reading() })
        waitUntilIdle(10)
        let again = DispatchSemaphore(value: 0)
        XCTAssertFalse(OCRService.startWarmUp(force: false, timeout: 5) { again.signal(); return self.reading() })
        XCTAssertEqual(again.wait(timeout: .now() + 0.3), .timedOut)
    }

    // MARK: Vision real

    /// Vision real. Imagem sem texto: o preciso volta vazio e a leitura cai uma vez para o rápido.
    func testEmptyAccurateFallsBackToFastOnce() throws {
        let reading = try OCRService.read(blankBuffer(), options: slowVision)
        XCTAssertEqual(reading.level, .fast)
        XCTAssertEqual(reading.fallback, .empty)
        XCTAssertTrue(reading.lines.isEmpty)
    }

    /// Vision real. Só prova que o caminho do filtro não lança erro; não mede se o contraste ajuda.
    func testContrastPathRuns() throws {
        var opts = slowVision; opts.contrast = 1.2
        XCTAssertNoThrow(try OCRService.read(blankBuffer(), options: opts))
    }

    /// Vision real. Cartão desenhado no tamanho que a captura entrega, do OCR até a oferta. Endereços sintéticos.
    /// Não é o layout do Uber: prova que Vision, filtro de confiança e parser se falam, não a leitura na rua.
    func testDrawnCardGoesFromVisionToOffer() throws {
        let rows: [(text: String, size: CGFloat)] = [
            ("Moto", 22), ("R$ 7,02", 44), ("Est. de R$1,63/km", 20), ("4 min • 1.1 km", 24),
            ("Rua Exemplo, Bairro, Rio de Janeiro", 20), ("4,89 (1478)", 20), ("9 minutos • 3.2 km", 24),
            ("Rua Modelo, 1, Bairro, Rio de Janeiro", 20), ("Tenho interesse", 28),
        ]
        let size = CGSize(width: 589, height: 1278)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            var y: CGFloat = 560
            for row in rows {
                (row.text as NSString).draw(at: CGPoint(x: 32, y: y),
                                            withAttributes: [.font: UIFont.systemFont(ofSize: row.size, weight: .semibold),
                                                             .foregroundColor: UIColor.black])
                y += row.size + 34
            }
        }
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
        let buffer = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height),
                                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        try XCTUnwrap(context).draw(try XCTUnwrap(image.cgImage), in: CGRect(origin: .zero, size: size))
        CVPixelBufferUnlockBaseAddress(buffer, [])

        for contrast in [nil, 1.2] {
            var opts = slowVision
            opts.contrast = contrast
            let reading = try OCRService.read(buffer, options: opts)
            let offer = try XCTUnwrap(OfferParser.parse(lines: reading.lines), reading.lines.joined(separator: " | "))
            XCTAssertEqual(offer.fare, 7.02, accuracy: 0.001)
            XCTAssertEqual(offer.pickupKm, 1.1, accuracy: 0.001)
            XCTAssertEqual(offer.tripKm, 3.2, accuracy: 0.001)
            XCTAssertNotNil(reading.visionSeconds)
            XCTAssertNotNil(reading.minNumberConfidence)
        }
    }

    // MARK: Aviso de leitura travada

    func testStuckNotificationLinesAreOwnLines() {
        XCTAssertTrue(OfferParser.isOwnLine("Leitura travada"))
        XCTAssertTrue(OfferParser.isOwnLine("O leitor de texto do iPhone parou de responder. Feche o app e abra de novo."))
        // O OCR pode quebrar o corpo em duas linhas: cada pedaço precisa casar sozinho.
        XCTAssertTrue(OfferParser.isOwnLine("O leitor de texto do iPhone parou de"))
        XCTAssertTrue(OfferParser.isOwnLine("responder. Feche o app e abra de novo."))
        XCTAssertTrue(OfferParser.isOwnLine("parou de responder. Feche o app e"))
    }
}
