import CoreVideo
import XCTest
@testable import UberMotoHelper

/// Limite de pedidos ao Vision, prazo e reserva no modo rápido. O trabalho do Vision é trocado por um
/// bloco de teste via `work`, então estes testes não dependem do modelo do iOS.
final class OCRServiceTests: XCTestCase {

    private func blankBuffer() -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &pb)
        return pb!
    }

    private func reading() -> OCRService.Reading {
        OCRService.Reading(lines: ["x"], minNumberConfidence: nil, level: .fast)
    }

    /// O Vision real no simulador do CI leva dezenas de segundos na primeira chamada (run 48659409028).
    /// Os testes que usam o Vision de verdade têm prazo largo e os demais esperam o estado zerar antes.
    private func waitUntilIdle(_ seconds: TimeInterval = 150, file: StaticString = #filePath, line: UInt = #line) {
        let limit = Date().addingTimeInterval(seconds)
        while OCRService.stuckAccurateCount > 0, Date() < limit { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(OCRService.stuckAccurateCount, 0, "accurate abandonado não voltou", file: file, line: line)
    }

    private var slowVision: OCRService.Options {
        var options = OCRService.Options(); options.timeout = 120
        return options
    }

    override func setUp() {
        super.setUp()
        waitUntilIdle()
    }

    func testNeverMoreThanTwoInFlight() {
        let pb = blankBuffer()
        let lock = NSLock()
        var current = 0, peak = 0
        let group = DispatchGroup()
        for _ in 0..<6 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                var opts = OCRService.Options(); opts.timeout = 5
                _ = try? OCRService.attempt(pb, level: .fast, options: opts) {
                    lock.withLock { current += 1; peak = max(peak, current) }
                    Thread.sleep(forTimeInterval: 0.2)
                    lock.withLock { current -= 1 }
                    return self.reading()
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(peak, OCRService.maxConcurrent)
    }

    /// Pedido abandonado por timeout continua ocupando a vaga até o Vision voltar, e a vaga volta depois.
    func testTimedOutWorkKeepsSlotUntilItReturns() throws {
        let pb = blankBuffer()
        var short = OCRService.Options(); short.timeout = 0.1
        for _ in 0..<OCRService.maxConcurrent {
            XCTAssertThrowsError(try OCRService.attempt(pb, level: .fast, options: short) {
                Thread.sleep(forTimeInterval: 0.8); return self.reading()
            }) { XCTAssertEqual($0 as? OCRService.OCRError, .timeout) }
        }
        // As duas vagas presas: até o pedido rápido estoura esperando vaga.
        XCTAssertThrowsError(try OCRService.attempt(pb, level: .fast, options: short) { self.reading() })
        Thread.sleep(forTimeInterval: 1.0)
        var normal = OCRService.Options(); normal.timeout = 2
        XCTAssertEqual(try OCRService.attempt(pb, level: .fast, options: normal) { self.reading() }.lines, ["x"])
    }

    /// Erro também devolve a vaga (defer).
    func testErrorReleasesSlot() throws {
        let pb = blankBuffer()
        var opts = OCRService.Options(); opts.timeout = 1
        for _ in 0..<(OCRService.maxConcurrent * 3) {
            XCTAssertThrowsError(try OCRService.attempt(pb, level: .fast, options: opts) {
                throw CocoaError(.featureUnsupported)
            })
        }
        XCTAssertEqual(try OCRService.attempt(pb, level: .fast, options: opts) { self.reading() }.lines, ["x"])
    }

    /// Accurate travado: enquanto não volta, a leitura seguinte vai direto ao rápido.
    func testStuckAccurateIsCountedAndCleared() throws {
        let pb = blankBuffer()
        var short = OCRService.Options(); short.timeout = 0.1
        XCTAssertThrowsError(try OCRService.attempt(pb, level: .accurate, options: short) {
            Thread.sleep(forTimeInterval: 0.5); return self.reading()
        })
        XCTAssertEqual(OCRService.stuckAccurateCount, 1)
        waitUntilIdle(10)   // não depende de quando a fila utilitária ganha CPU no runner
    }

    /// Imagem sem texto: o preciso volta vazio e a leitura cai uma vez para o rápido, com o motivo.
    func testEmptyAccurateFallsBackToFastOnce() throws {
        let reading = try OCRService.read(blankBuffer(), options: slowVision)
        XCTAssertEqual(reading.level, .fast)
        XCTAssertEqual(reading.fallback, .empty)
        XCTAssertTrue(reading.lines.isEmpty)
    }

    func testContrastPathRuns() throws {
        var opts = slowVision; opts.contrast = 1.2
        XCTAssertNoThrow(try OCRService.read(blankBuffer(), options: opts))
    }
}
