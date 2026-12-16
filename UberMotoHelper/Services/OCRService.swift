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
/// porque a revisão continua a 3 com o modelo novo.
///
/// O que este serviço faz, e o que não faz:
/// 1. cada tentativa tem prazo (`Options.timeout`), porque `perform` é síncrono e não tem cancelamento;
/// 2. timeout, erro ou leitura TOTALMENTE vazia no `.accurate` geram UMA nova tentativa no `.fast`.
///    Perda parcial de linhas não é detectada aqui. Quem recebe decide o que fazer com leitura do `.fast`
///    (`Reading.level`): o FrameProcessor só mede, não avisa, porque o `.fast` troca dígitos;
///    o `.accurate` que estourou o prazo não é perdido: quando volta, o resultado sai por `onLateAccurate`,
///    senão um `.accurate` lento e correto (12 s, por exemplo) nunca mais avisaria oferta;
/// 3. no máximo `maxConcurrent` pedidos ao Vision em voo, contando os abandonados por timeout;
/// 4. o primeiro uso do Vision no processo é lento (modelos), então há um aquecimento único e as leituras
///    esperam por ele em vez de empilhar pedidos frios.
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
        /// O aquecimento ainda não terminou dentro do prazo desta leitura. Nenhum pedido foi feito ao Vision.
        case warmingUp
    }

    struct Reading: Sendable {
        let lines: [String]
        /// Menor confiança do Vision entre as linhas com tarifa, distância ou minutos (0 a 1). nil se nenhuma tem.
        /// Até 16/12/2026 contava toda linha com algarismo (relógio, nota), e quase tudo caía em "abaixo de 50".
        let minNumberConfidence: Double?
        var level: Level = .accurate
        /// nil = leitura veio do `.accurate` na primeira tentativa.
        var fallback: Fallback?
        /// Domínio e código do erro que levou à reserva. nil = não houve erro.
        var fallbackDetail: String?
        /// Quanto o Vision levou neste pedido, sem a espera por vaga. nil = leitura de teste.
        var visionSeconds: Double?
    }

    static func errorLabel(_ error: Error) -> String {
        if let known = error as? OCRError { return known == .timeout ? "prazo" : "aquecimento" }
        let failure = error as NSError
        return MapLookupOutcome.label(domain: failure.domain, code: failure.code)
    }

    struct Options: Sendable {
        /// Prazo de cada tentativa, contando a espera por vaga.
        var timeout: TimeInterval = 10
        /// Região do cartão em coordenadas normalizadas do Vision (origem embaixo à esquerda).
        /// nil = tela inteira. Sem região medida em print real, fica nil (regra do projeto: nada de layout imaginado).
        var regionOfInterest: CGRect?
        /// Contraste do CIColorControls antes do OCR. nil = sem filtro. Ganho não medido neste app.
        var contrast: Double?
        /// `preferBackgroundProcessing` do Vision. Desligado por padrão: a leitura já roda fora da main
        /// thread e a dica pode alongar o pedido, o que com prazo viraria mais timeout. Não medido.
        var preferBackground = false

        /// Lê os interruptores de Ajustes. Desligados por padrão.
        static func current() -> Options {
            var options = Options()
            if SettingsStore.ocrContrastBoost { options.contrast = 1.2 }
            options.preferBackground = SettingsStore.ocrPreferBackground
            return options
        }
    }

    /// Limite de pedidos ao Vision ao mesmo tempo.
    static let maxConcurrent = 2
    /// Prazo do aquecimento. Passou disso, ele é abandonado (conta como `.accurate` travado) e a leitura
    /// para de esperar por ele. Pior caso: esse tempo sem aviso de oferta, só com a métrica "adiada".
    static let warmUpTimeout: TimeInterval = 60

    private static let slots = DispatchSemaphore(value: maxConcurrent)
    private static let visionQueue = DispatchQueue(label: "ubermoto.vision", qos: .utility, attributes: .concurrent)
    /// Na CPU de propósito: o OCR roda com o app em segundo plano, onde o iOS recusa trabalho de GPU.
    private static let ciContext = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])

    // Tudo abaixo só é lido ou escrito com `stateLock`.
    private static let stateLock = NSLock()
    private static var inFlight = 0
    private static var abandoned = 0
    private static var stuckAccurate = 0
    private static var degradedSince: Date?
    private static var warmStarted = false
    private static var warming = false
    private static let warmCondition = NSCondition()

    static func recognizeLines(in pixelBuffer: CVPixelBuffer) throws -> [String] {
        try read(pixelBuffer).lines
    }

    /// `.accurate` primeiro; timeout, erro ou vazio caem uma vez para o `.fast`. Erro do `.fast` sobe.
    /// `onLateAccurate` recebe, na fila do Vision, o resultado de um `.accurate` desta chamada que estourou
    /// o prazo e voltou depois. Quem recebe decide se ainda serve (idade do quadro).
    static func read(_ pixelBuffer: CVPixelBuffer, options: Options = Options(),
                     onLateAccurate: (@Sendable (Reading) -> Void)? = nil) throws -> Reading {
        guard waitForWarmUp(timeout: options.timeout) else { throw OCRError.warmingUp }
        let reason: Fallback
        var detail: String?
        if stateLock.withLock({ stuckAccurate > 0 }) {
            reason = .accurateStuck
        } else {
            do {
                let reading = try attempt(pixelBuffer, level: .accurate, options: options, onLate: onLateAccurate)
                if !reading.lines.isEmpty { return reading }
                reason = .empty
            } catch OCRError.timeout {
                reason = .timeout
            } catch {
                reason = .error
                detail = errorLabel(error)
            }
        }
        var reading = try attempt(pixelBuffer, level: .fast, options: options)
        reading.fallback = reason
        reading.fallbackDetail = detail
        return reading
    }

    /// Uma tentativa com prazo. A vaga só é devolvida quando o Vision de fato retorna (fim do bloco de
    /// trabalho, que não tem saída antecipada), então um pedido abandonado por timeout continua contando
    /// no limite até terminar.
    /// `onLate` é chamado na fila do Vision se o trabalho terminar com sucesso depois de abandonado.
    static func attempt(_ pixelBuffer: CVPixelBuffer, level: Level, options: Options,
                        work: (@Sendable () throws -> Reading)? = nil,
                        onLate: (@Sendable (Reading) -> Void)? = nil) throws -> Reading {
        let deadline = DispatchTime.now() + options.timeout
        guard slots.wait(timeout: deadline) == .success else { throw OCRError.timeout }

        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        let run = work ?? { try perform(pixelBuffer, level: level, options: options) }
        stateLock.withLock { inFlight += 1 }
        visionQueue.async {
            // `Result { }` captura qualquer erro do trabalho, então a vaga é sempre devolvida abaixo.
            let result = Result { try run() }
            box.store(result)
            // Mesma trava do lado que abandona: o `+= 1` de lá sempre vem antes deste `-= 1`.
            let wasAbandoned = stateLock.withLock { () -> Bool in
                inFlight -= 1
                guard box.abandoned else { return false }
                abandoned -= 1
                if level == .accurate { stuckAccurate -= 1 }
                refreshDegradedLocked()
                return true
            }
            slots.signal()
            done.signal()
            if wasAbandoned, case .success(let late) = result { onLate?(late) }
        }
        if done.wait(timeout: deadline) == .success { return try box.get() }
        let gaveUp = stateLock.withLock { () -> Bool in
            guard box.markAbandoned() else { return false }
            abandoned += 1
            if level == .accurate { stuckAccurate += 1 }
            refreshDegradedLocked()
            return true
        }
        // O trabalho terminou entre o fim do prazo e a marcação: o resultado existe, não se joga fora.
        if !gaveUp { return try box.get() }
        throw OCRError.timeout
    }

    /// Com `stateLock` tomada. Degradado = há `.accurate` abandonado em voo (toda leitura sai pelo `.fast`,
    /// que não avisa) ou os abandonados ocupam todas as vagas (nenhuma leitura roda). Um `.fast` preso
    /// sozinho não conta: a outra vaga segue lendo e avisando. O relógio começa quando a condição aparece.
    private static func refreshDegradedLocked() {
        if stuckAccurate > 0 || abandoned >= maxConcurrent {
            if degradedSince == nil { degradedSince = Date() }
        } else {
            degradedSince = nil
        }
    }

    private static func perform(_ pixelBuffer: CVPixelBuffer, level: Level, options: Options) throws -> Reading {
        let request = VNRecognizeTextRequest()
        // .fast confunde 1/7 e vírgula, o que estraga km e R$. Por isso só entra como reserva.
        request.recognitionLevel = level == .accurate ? .accurate : .fast
        request.recognitionLanguages = ["pt-BR"]
        request.usesLanguageCorrection = false         // correção de idioma "conserta" números para palavras
        request.minimumTextHeight = 0.012              // ignora texto miúdo da barra de status e rodapés
        if options.preferBackground { request.preferBackgroundProcessing = true }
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
        let started = DispatchTime.now()
        try handler.perform([request])
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9

        let observations = request.results ?? []
        // Vision usa origem no canto inferior esquerdo: maior Y = mais alto na tela.
        let candidates = observations
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .compactMap { $0.topCandidates(1).first }
        let numeric = candidates.filter { OfferParser.carriesOfferNumber($0.string) }
        return Reading(lines: candidates.map(\.string),
                       minNumberConfidence: numeric.map { Double($0.confidence) }.min(),
                       level: level, visionSeconds: seconds)
    }

    // MARK: - Aquecimento

    /// Primeira chamada ao Vision no processo carrega os modelos. No simulador do CI passou de 10 s
    /// (run 48659409028) e levou 24,5 s (run 48662516033). No iPhone não foi medido. Roda UMA vez por
    /// processo, ao iniciar o monitor, com o app ainda na frente (leitura pausada). Enquanto ele roda,
    /// `read` espera em vez de disparar outro pedido frio. Imagem vazia pode não carregar o reconhecedor
    /// inteiro: é redução de risco, não garantia.
    static func warmUp() {
        startWarmUp(force: false, timeout: warmUpTimeout, work: nil)
    }

    /// `force` e `work` existem para teste. Devolve false se o aquecimento já tinha sido iniciado.
    @discardableResult
    static func startWarmUp(force: Bool, timeout: TimeInterval,
                            work: (@Sendable () throws -> Reading)?) -> Bool {
        warmCondition.lock()
        if (warmStarted && !force) || warming {
            warmCondition.unlock()
            return false
        }
        warmStarted = true
        warming = true
        warmCondition.unlock()

        visionQueue.async {
            defer {
                warmCondition.lock()
                warming = false
                warmCondition.broadcast()
                warmCondition.unlock()
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { return }
            var options = Options()
            options.timeout = timeout
            // Só o `.accurate`: é o único nível que avisa oferta, e aquecer o `.fast` dobraria a espera.
            _ = try? attempt(buffer, level: .accurate, options: options, work: work)
        }
        return true
    }

    /// true = sem aquecimento em curso (nunca começou ou já terminou). false = ainda aquecendo no prazo.
    private static func waitForWarmUp(timeout: TimeInterval) -> Bool {
        let limit = Date().addingTimeInterval(timeout)
        warmCondition.lock()
        defer { warmCondition.unlock() }
        while warming {
            if !warmCondition.wait(until: limit) { return !warming }
        }
        return true
    }

    // MARK: - Estado para diagnóstico e teste

    /// `.accurate` abandonados por timeout que ainda não voltaram.
    static var stuckAccurateCount: Int { stateLock.withLock { stuckAccurate } }
    /// Aquecimento em curso (as leituras esperam por ele).
    static var isWarmingUp: Bool {
        warmCondition.lock()
        defer { warmCondition.unlock() }
        return warming
    }
    /// Pedidos ao Vision em voo agora, abandonados ou não.
    static var inFlightCount: Int { stateLock.withLock { inFlight } }
    /// Há quanto tempo o leitor está degradado (ver `refreshDegradedLocked`). nil = não está.
    /// Nesse estado nenhuma oferta nova é avisada até o Vision voltar.
    static func degradedSeconds(now: Date = Date()) -> TimeInterval? {
        stateLock.withLock { degradedSince.map { now.timeIntervalSince($0) } }
    }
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
