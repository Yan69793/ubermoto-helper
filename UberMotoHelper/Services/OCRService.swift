import CoreVideo
import Foundation
import Vision

/// OCR com Vision. Devolve as linhas ordenadas de cima para baixo, que é a ordem que o parser espera.
enum OCRService {

    struct Reading {
        let lines: [String]
        /// Menor confiança do Vision entre as linhas que têm algarismo (0 a 1). nil se nenhuma tem.
        /// Inclui linhas fora do cartão (relógio, nota do passageiro), então é só um indicador.
        let minNumberConfidence: Double?
    }

    static func recognizeLines(in pixelBuffer: CVPixelBuffer) throws -> [String] {
        try read(pixelBuffer).lines
    }

    static func read(_ pixelBuffer: CVPixelBuffer) throws -> Reading {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate          // .fast confunde 1/7 e vírgula, o que estraga km e R$
        request.recognitionLanguages = ["pt-BR"]
        request.usesLanguageCorrection = false         // correção de idioma "conserta" números para palavras
        request.minimumTextHeight = 0.012              // ignora texto miúdo da barra de status e rodapés

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        try handler.perform([request])

        let observations = request.results ?? []
        // Vision usa origem no canto inferior esquerdo: maior Y = mais alto na tela.
        let candidates = observations
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .compactMap { $0.topCandidates(1).first }
        let numeric = candidates.filter { $0.string.contains(where: \.isNumber) }
        return Reading(lines: candidates.map(\.string),
                       minNumberConfidence: numeric.map { Double($0.confidence) }.min())
    }
}
