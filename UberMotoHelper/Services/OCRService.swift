import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import Vision

/// OCR com Vision. Devolve as linhas ordenadas de cima para baixo, que é a ordem que o parser espera.
///
/// Regressão do iOS 27 (fóruns da Apple, threads 851862 e 845452, set. e out./2026, relato de terceiros,
/// não medido neste app): o modelo `.accurate` mudou sem mudar a revisão e passou a perder linhas e trocar
/// caracteres. O `.fast` foi relatado como igual ao do iOS 26. O mesmo relato vale para a API Swift
/// `RecognizeTextRequest` (thread 845452), então migrar de API não resolve, e fixar `revision` também não,
/// porque a revisão continua a 3 com o modelo novo. Por isso a defesa aqui é:
/// 1. cada tentativa tem prazo (`Options.timeout`), porque `perform` é síncrono e não tem cancelamento;
/// 2. timeout, erro ou leitura vazia no `.accurate` geram UMA nova tentativa no `.fast`;
/// 3. no máximo `maxConcurrent` pedidos ao Vision em voo, contando os abandonados por timeout.
enum OCRService {

    enum Level: String, Sendable { case accurate, fast }

    /// Por que a leitura caiu para o `.fast`. Vai para a telemetria.
    enum Fallback: String, Sendable {
        case timeout = "timeout"
        case error = "erro"
        case empty = "vazio"
        /// Um `.accurate` anterior estourou o prazo e ainda não voltou: este nem tenta o `.accurate`,
        /// para não prender as duas vagas com pedidos travados.
        case accurateStuck = "accurate ainda travado"
    }

    enum OCRError: Error, Equatable {
        /// Sem resposta no prazo, inclusive esperando vaga.
        case timeout
    }

    struct Reading: Sendable {
        let lines: [String]
        /// Menor confiança do Vision entre as linhas que têm algarismo (0 a 1). nil se nenhuma tem.
        /// Inclui linhas fora do cartão (relógio, nota do passageiro), então é só um indicador.
        let minNumberConfidence: Double?
        var level: Level = .accurate
        /// nil = leitura veio do `.accurate` na primeira tentativa.
        var fallback: Fallback?
    }

    struct Options: Sendable {
        /// Prazo de cada tentativa, contando a espera por vaga.
        var timeout: TimeInterval = 10
        /// Região do cartão em coordenadas normalizadas do Vision (origem embaixo à esquerda).
        /// nil = tela inteira. Sem região medida em print real, fica nil (regra do projeto: nada de layout imaginado).
        var regionOfInterest: CGRect?
        /// Contraste do CIColorControls antes do OCR. nil = sem filtro. Ganho não medido neste app.
        var contrast: Double?

        /// Lê os interruptores de Ajustes. Desligados por padrão.
        static func current() -> Options {
            var options = Options()
            if SettingsStore.ocrContrastBoost { options.contrast = 1.2 }
            return options
        }
    }

    /// Limite de pedidos ao Vision ao mesmo tempo.
    static let maxConcurrent = 2

    private static let slots = DispatchSemaphore(value: maxConcurrent)
    private static let visionQueue = DispatchQueue(label: "ubermoto.vision", qos: .utility, attributes: .concurrent)
    private static let stuckLock = NSLock()
    private static var stuckAccurate = 0
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    static func recognizeLines(in pixelBuffer: CVPixelBuffer) throws -> [String] {
        try read(pixelBuffer).lines
    }

    /// `.accurate` primeiro; timeout, erro ou vazio caem uma vez para o `.fast`. Erro do `.fast` sobe.
    static func read(_ pixelBuffer: CVPixelBuffer, options: Options = Options()) throws -> Reading {
        let reason: Fallback
        if stuckLock.withLock({ stuckAccurate > 0 }) {
            reason = .accurateStuck
        } else {
            do {
                let reading = try attempt(pixelBuffer, level: .accurate, options: options)
                if !reading.lines.isEmpty { return reading }
                reason = .empty
            } catch OCRError.timeout {
                reason = .timeout
            } catch {
                reason = .error
            }
        }
        var reading = try attempt(pixelBuffer, level: .fast, options: options)
        reading.fallback = reason
        return reading
    }

    /// Uma tentativa com prazo. A vaga só é devolvida quando o Vision de fato retorna (defer no bloco de
    /// trabalho), então um pedido abandonado por timeout continua contando no limite até terminar.
    static func attempt(_ pixelBuffer: CVPixelBuffer, level: Level, options: Options,
                        work: (@Sendable () throws -> Reading)? = nil) throws -> Reading {
        let deadline = DispatchTime.now() + options.timeout
        guard slots.wait(timeout: deadline) == .success else { throw OCRError.timeout }

        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        let run = work ?? { try perform(pixelBuffer, level: level, options: options) }
        visionQueue.async {
            defer {
                slots.signal()
                if box.abandoned && level == .accurate { stuckLock.withLock { stuckAccurate -= 1 } }
                done.signal()
            }
            box.store(Result { try run() })
        }
        guard done.wait(timeout: deadline) == .success else {
            // Marca abandono; se o trabalho terminou entre o wait e aqui, o defer já rodou e não conta.
            if box.markAbandoned(), level == .accurate { stuckLock.withLock { stuckAccurate += 1 } }
            throw OCRError.timeout
        }
        return try box.get()
    }

    private static func perform(_ pixelBuffer: CVPixelBuffer, level: Level, options: Options) throws -> Reading {
        let request = VNRecognizeTextRequest()
        // .fast confunde 1/7 e vírgula, o que estraga km e R$. Por isso só entra como reserva.
        request.recognitionLevel = level == .accurate ? .accurate : .fast
        request.recognitionLanguages = ["pt-BR"]
        request.usesLanguageCorrection = false         // correção de idioma "conserta" números para palavras
        request.minimumTextHeight = 0.012              // ignora texto miúdo da barra de status e rodapés
        request.preferBackgroundProcessing = true
        if let roi = options.regionOfInterest { request.regionOfInterest = roi }

        let handler: VNImageRequestHandler
        if let contrast = options.contrast {
            let filter = CIFilter.colorControls()
            filter.inputImage = CIImage(cvPixelBuffer: pixelBuffer)
            filter.contrast = Float(contrast)
            guard let output = filter.outputImage else { throw CocoaError(.featureUnsupported) }
            handler = VNImageRequestHandler(ciImage: output, orientation: .up,
                                            options: [.ciContext: ciContext])
        } else {
            handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        }
        try handler.perform([request])

        let observations = request.results ?? []
        // Vision usa origem no canto inferior esquerdo: maior Y = mais alto na tela.
        let candidates = observations
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .compactMap { $0.topCandidates(1).first }
        let numeric = candidates.filter { $0.string.contains(where: \.isNumber) }
        return Reading(lines: candidates.map(\.string),
                       minNumberConfidence: numeric.map { Double($0.confidence) }.min(),
                       level: level)
    }

    /// Primeira chamada ao Vision no processo carrega os modelos. No simulador do CI (run 48659409028)
    /// passou de 10 s nos dois níveis. No iPhone não foi medido. Chamado ao iniciar o monitor, com o app
    /// ainda na frente (leitura pausada), para a primeira oferta não pagar essa espera. Usa uma vaga.
    /// Imagem vazia pode não carregar o reconhecedor inteiro: é redução de risco, não garantia.
    static func warmUp() {
        visionQueue.async {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { return }
            var options = Options()
            options.timeout = 120
            _ = try? attempt(buffer, level: .accurate, options: options)
            _ = try? attempt(buffer, level: .fast, options: options)
        }
    }

    /// Pedidos ainda em voo depois de abandonados (para teste e diagnóstico).
    static var stuckAccurateCount: Int { stuckLock.withLock { stuckAccurate } }
}

/// Resultado entregue entre a fila do Vision e quem espera, com marca de abandono.
private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<OCRService.Reading, Error>?
    private var finished = false
    private var _abandoned = false

    func store(_ value: Result<OCRService.Reading, Error>) {
        lock.withLock { result = value; finished = true }
    }

    var abandoned: Bool { lock.withLock { _abandoned } }

    /// true se marcou (o trabalho ainda não tinha terminado).
    func markAbandoned() -> Bool {
        lock.withLock {
            guard !finished else { return false }
            _abandoned = true
            return true
        }
    }

    func get() throws -> OCRService.Reading {
        try lock.withLock { result }!.get()
    }
}
