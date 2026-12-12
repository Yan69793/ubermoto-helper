import CoreGraphics
import Foundation
import UIKit
import Vision

/// Lê prints do Uber Driver escolhidos na fototeca. Tudo no aparelho: a imagem não sai do iPhone.
/// Separado do `OCRService` da captura, que tem vagas e prazos próprios para quadros ao vivo.
enum TripImportService {

    enum ImportError: Error { case timeout }

    /// Prazo por print. O Vision é síncrono e sem cancelamento: passou disso, o print conta como não lido.
    static let timeout: TimeInterval = 60

    /// Redesenha em pé: JPEG com orientação EXIF chegaria deitado ao Vision.
    static func uprightImage(from data: Data) -> CGImage? {
        guard let image = UIImage(data: data) else { return nil }
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format)
            .image { _ in image.draw(in: CGRect(origin: .zero, size: image.size)) }
            .cgImage
    }

    /// `.accurate` primeiro. Se não sair nenhuma viagem nem cancelada, tenta o `.fast` e fica com a leitura
    /// que achou mais viagens. A revisão antes de salvar é a conferência: o `.fast` pode trocar dígitos.
    static func read(_ image: CGImage) async -> TripParseResult {
        var result = TripParseResult()
        if let boxes = try? await recognize(image, level: .accurate) {
            result = TripParser.parse(lines: TripParser.rows(from: boxes))
        }
        if result.trips.isEmpty && result.cancelled == 0,
           let boxes = try? await recognize(image, level: .fast) {
            let alternative = TripParser.parse(lines: TripParser.rows(from: boxes))
            if alternative.trips.count > result.trips.count { result = alternative }
        }
        return result
    }

    static func recognize(_ image: CGImage, level: VNRequestTextRecognitionLevel) async throws -> [OCRBox] {
        try await withCheckedThrowingContinuation { continuation in
            let gate = ContinuationGate(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                gate.finish(Result { try perform(image, level: level) })
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                gate.finish(.failure(ImportError.timeout))
            }
        }
    }

    private static func perform(_ image: CGImage, level: VNRequestTextRecognitionLevel) throws -> [OCRBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.recognitionLanguages = ["pt-BR"]
        request.usesLanguageCorrection = false      // correção de idioma troca número por palavra
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        // Vision mede com origem embaixo à esquerda: `y` de cima para baixo é 1 - centro.
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let box = observation.boundingBox
            return OCRBox(text: text, x: box.minX, y: 1 - box.midY, height: box.height)
        }
    }
}

/// Garante que a continuação seja retomada uma vez só (resultado ou prazo, o que vier primeiro).
private final class ContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[OCRBox], Error>?

    init(_ continuation: CheckedContinuation<[OCRBox], Error>) { self.continuation = continuation }

    func finish(_ result: Result<[OCRBox], Error>) {
        let pending: CheckedContinuation<[OCRBox], Error>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }
}
