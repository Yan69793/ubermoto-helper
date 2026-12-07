import CoreVideo
import Foundation
import Vision

/// OCR com Vision. Devolve as linhas ordenadas de cima para baixo, que é a ordem que o parser espera.
enum OCRService {

    static func recognizeLines(in pixelBuffer: CVPixelBuffer) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate          // .fast confunde 1/7 e vírgula, o que estraga km e R$
        request.recognitionLanguages = ["pt-BR"]
        request.usesLanguageCorrection = false         // correção de idioma "conserta" números para palavras
        request.minimumTextHeight = 0.012              // ignora texto miúdo da barra de status e rodapés

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        try handler.perform([request])

        let observations = request.results ?? []
        // Vision usa origem no canto inferior esquerdo: maior Y = mais alto na tela.
        return observations
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .compactMap { $0.topCandidates(1).first?.string }
    }
}
