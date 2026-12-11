import CoreVideo
import XCTest
@testable import UberMotoHelper

/// Padding de linha no CVPixelBuffer: a amostragem tem de andar pelo `bytesPerRow` real e tirar o tamanho
/// do pixel do formato. Cada pixel recebe um valor que depende só da coluna; o padding recebe 0xEE, que
/// nenhum pixel usa. Se a leitura pular para o lugar errado, aparece valor trocado ou 0xEE.
final class FrameProcessorLumaTests: XCTestCase {

    private let paddingByte: UInt8 = 0xEE
    private func value(atColumn x: Int) -> UInt8 { UInt8(x % 200) }   // nunca 0xEE (238)

    private func makeBuffer(width: Int, height: Int, format: OSType, alignment: Int = 64) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferBytesPerRowAlignmentKey: alignment,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
        ]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attrs as CFDictionary, &buffer)
        XCTAssertEqual(status, kCVReturnSuccess)
        let pb = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let planar = CVPixelBufferIsPlanar(pb)
        let base = (planar ? CVPixelBufferGetBaseAddressOfPlane(pb, 0) : CVPixelBufferGetBaseAddress(pb))!
            .assumingMemoryBound(to: UInt8.self)
        let rowBytes = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
        let bpp = format == kCVPixelFormatType_32BGRA ? 4 : 1
        for y in 0..<height {
            let row = base + y * rowBytes
            for i in 0..<rowBytes { row[i] = paddingByte }
            for x in 0..<width {
                let v = value(atColumn: x)
                for k in 0..<bpp { row[x * bpp + k] = v }   // BGRA cinza: B = G = R = v, alfa = v
            }
        }
        return pb
    }

    private func expectedSignature(width: Int, height: Int, cols: Int = 24, rows: Int = 48) -> [UInt8] {
        var out: [UInt8] = []
        for _ in 0..<rows {
            for c in 0..<cols { out.append(value(atColumn: min(width - 1, (c * width + width / 2) / cols))) }
        }
        return out
    }

    /// Largura múltipla de 90, pedida em 10/12/2026: 90, 180, 270 e 630 no plano Y e em BGRA.
    func testWidthMultipleOf90WithPaddingReadsRightPixels() throws {
        for width in [90, 180, 270, 630] {
            for format in [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_32BGRA] {
                let pb = try makeBuffer(width: width, height: 120, format: format)
                let planar = CVPixelBufferIsPlanar(pb)
                let rowBytes = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, 0) : CVPixelBufferGetBytesPerRow(pb)
                let bpp = format == kCVPixelFormatType_32BGRA ? 4 : 1
                XCTAssertGreaterThan(rowBytes, width * bpp, "largura \(width) sem padding, o teste não prova nada")

                let signature = FrameProcessor.lumaSignature(pb)
                var expected = expectedSignature(width: width, height: 120)
                if bpp == 4 {   // BGRA cinza: (29 + 150 + 77) * v >> 8 = v
                    expected = expected.map { UInt8((256 * Int($0)) >> 8) }
                }
                XCTAssertEqual(signature, expected, "largura \(width), formato \(format)")
                XCTAssertFalse(signature.contains(paddingByte), "leu padding, largura \(width)")
            }
        }
    }

    /// Caso em que a conta antiga (`bytesPerRow / width`) errava: plano Y de largura 30 com linha de
    /// 64 bytes dá 2 bytes por pixel e lê a coluna 2x.
    func testNarrowPlaneWhereOldDivisionFailed() throws {
        let pb = try makeBuffer(width: 30, height: 60, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        XCTAssertGreaterThanOrEqual(rowBytes / 30, 2, "alinhamento não reproduziu o caso antigo")
        XCTAssertEqual(FrameProcessor.lumaSignature(pb), expectedSignature(width: 30, height: 60))
    }

    /// Buffer real de 10 bits (x420): cada amostra do Y ocupa 16 bits little-endian com o valor nos bits
    /// altos. O byte lido tem de ser o alto (deslocamento 1), nunca o baixo nem o do vizinho.
    func testTenBitPlaneReadsHighByte() throws {
        let width = 90, height = 60
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                         kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                                         attrs as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let pb = buffer else {
            throw XCTSkip("este runner não cria buffer x420 (status \(status))")
        }
        CVPixelBufferLockBaseAddress(pb, [])
        let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        XCTAssertGreaterThanOrEqual(rowBytes, width * 2)
        for y in 0..<height {
            let row = base + y * rowBytes
            for i in 0..<rowBytes { row[i] = paddingByte }
            for x in 0..<width {
                row[x * 2] = 0x11                    // byte baixo: nunca pode aparecer na assinatura
                row[x * 2 + 1] = value(atColumn: x)  // byte alto
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        let signature = FrameProcessor.lumaSignature(pb)
        XCTAssertEqual(signature, expectedSignature(width: width, height: height))
        XCTAssertFalse(signature.contains(0x11))
    }

    func testLayoutComesFromFormat() {
        XCTAssertEqual(FrameProcessor.lumaLayout(for: kCVPixelFormatType_32BGRA, planar: false)?.bytesPerPixel, 4)
        XCTAssertEqual(FrameProcessor.lumaLayout(for: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, planar: true)?.bytesPerPixel, 1)
        let tenBit = FrameProcessor.lumaLayout(for: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, planar: true)
        XCTAssertEqual(tenBit?.bytesPerPixel, 2)
        XCTAssertEqual(tenBit?.byteOffset, 1)
        XCTAssertNil(FrameProcessor.lumaLayout(for: kCVPixelFormatType_24RGB, planar: false))
        // Planar desconhecido: comportamento antigo limitado a 1 ou 2 bytes.
        XCTAssertEqual(FrameProcessor.fallbackPlanarLayout(bytesPerRow: 640, width: 590).bytesPerPixel, 1)
        XCTAssertEqual(FrameProcessor.fallbackPlanarLayout(bytesPerRow: 256, width: 30).bytesPerPixel, 2)
    }
}
