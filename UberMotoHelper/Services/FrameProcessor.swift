import CoreVideo
import Foundation

/// Decide quando um frame merece OCR e transforma o frame em oferta analisada.
///
/// Regras, para não queimar bateria e não perder oferta:
/// 1. pausado com o app em primeiro plano (a tela do próprio app tem R$ e km e viraria oferta falsa);
/// 2. OCR se a tela mudou (assinatura de luminância numa grade 24x48) OU se passou `forceInterval`
///    desde o último OCR (pega cartão novo com o mesmo layout, em que só os dígitos mudam);
/// 3. intervalo mínimo de 1,5 s entre OCRs e um OCR por vez. Frame que chega na janela fechada fica
///    guardado como pendente e é processado quando a janela abre, para o último estado da tela não se perder.
///    O quadro quase igual ao último lido também espera, até a vez do forçado, em vez de sumir;
/// 4. a mesma oferta (mesma tarifa e km) não é entregue de novo por 60 s.
final class FrameProcessor: @unchecked Sendable {

    struct Output: Sendable {
        let offer: ParsedOffer
        let rawText: String
        /// Sessão em que a oferta foi lida. nil = teste manual, sem captura.
        var epoch: Int? = nil
        /// Oferta já avisada que voltou com o botão "Aceitar". Avisa de novo, mas é a mesma oferta.
        var isReoffer = false
    }

    /// Leitura precisa da sessão em curso, com ou sem oferta. Só quem acompanha a corrida usa.
    struct Screen: Sendable {
        let navigation: NavigationReading?
        /// Cartão "Viagem encontrada" com "Iniciar navegação".
        let acceptedOffer: ParsedOffer?
        let phrases: Set<String>
        let at: Date
        var epoch: Int? = nil
        /// Pedidos da lista da Lalamove, só os lidos por inteiro.
        var lalamoveCards: [LalamoveParser.Card] = []
    }

    var onOffer: (@Sendable (Output) -> Void)?
    var onScreen: (@Sendable (Screen) -> Void)?
    var onDebugText: (@Sendable (String) -> Void)?
    /// Telemetria (pesquisa de 10/12/2026). Só observa: nenhuma regra abaixo depende dela.
    var onMetric: (@Sendable (CaptureEvent) -> Void)?
    /// "Leitura travada": leitor degradado há mais de `stuckAlertAfter`, ou oferta perdida porque o preciso
    /// voltou depois da vida útil do cartão. Uma vez por episódio.
    var onOCRStuck: (@Sendable () -> Void)?

    // Costuras para teste. Em produção são o OCRService.
    /// Lê um quadro. O segundo argumento recebe o `.accurate` que estourou o prazo e voltou depois.
    var readFrame: @Sendable (CVPixelBuffer, @escaping @Sendable (OCRService.Reading) -> Void) throws -> OCRService.Reading = { buffer, onLate in
        try OCRService.read(buffer, options: .current(), onLateAccurate: onLate)
    }
    /// O modo preciso não pode ler agora (preso num pedido abandonado, ou aquecendo).
    var accurateUnavailable: @Sendable () -> Bool = { OCRService.stuckAccurateCount > 0 || OCRService.isWarmingUp }
    var degradedSeconds: @Sendable () -> TimeInterval? = { OCRService.degradedSeconds() }
    /// Teste: chamado quando um `runOCR` termina tudo, inclusive a limpeza. Em produção fica nil.
    var onRunFinished: (@Sendable () -> Void)?

    private let queue: DispatchQueue
    private let timers: DispatchQueue

    /// O app usa `.utility`, para não disputar processador com o Uber. Só os testes sobem a prioridade: na máquina
    /// carregada do CI a fila de baixa prioridade já ficou mais de 30 s sem rodar (15/12/2026).
    init(qos: DispatchQoS.QoSClass = .utility) {
        queue = DispatchQueue(label: "ubermoto.ocr", qos: DispatchQoS(qosClass: qos, relativePriority: 0))
        timers = DispatchQueue.global(qos: qos)
    }

    private let lock = NSLock()
    // Tudo abaixo só é lido ou escrito com `lock`.
    private var busy = false
    private var paused = false
    private var lastOCR = Date.distantPast
    private var lastSignature: [UInt8] = []
    private var pending: CVPixelBuffer?
    private var pendingSignature: [UInt8] = []
    private var pendingAt = Date.distantPast
    /// O pendente é um quadro que o modo preciso ainda não leu (saiu em sombra ou foi adiado).
    private var pendingIsRetry = false
    /// O pendente mudou pouco e só deve ser lido quando o forçado venceria.
    private var pendingIsHeld = false
    private var stuckCheckScheduled = false
    /// A verificação por relógio venceu com o app na frente (não alerta pausado). Ao voltar para o Uber,
    /// confere de novo, senão um episódio em curso ficaria sem aviso com a tela parada. O reset desarma.
    private var stuckCheckDeferred = false
    /// Muda a cada `reset()` (iniciar e parar). Trabalho de uma sessão anterior que volta depois não
    /// mexe na fila nem avisa nada.
    private var epoch = 0
    /// Quadro mais novo que já virou aviso. Leitura de quadro mais velho (atrasada ou relida) não avisa,
    /// senão o cartão da tela voltaria para uma oferta que já foi embora.
    private var newestDeliveredFrameAt = Date.distantPast
    private var newestScreenAt = Date.distantPast
    private var flushScheduled = false
    private var flushDue = Date.distantFuture
    /// Só o despertar mais novo vale: quadro com pressa não espera o de um quadro sem pressa.
    private var flushToken = 0
    /// Ofertas já avisadas, com o último botão lido em cada uma.
    private var recentOffers: [String: (at: Date, button: OfferParser.UberButton?)] = [:]
    /// Consenso 2 de 3 em sombra: só mede, não decide se a oferta é avisada.
    private var consensus = OfferConsensus()
    private var formatReported = false
    private var stuckReported = false

    var minInterval: TimeInterval = 1.5          // `var` só para teste
    var forceInterval: TimeInterval = 4.0
    let changeThreshold: Double = 6.0    // diferença média de luminância (0-255) para considerar "mudou"
    let dedupeWindow: TimeInterval = 60
    /// Leitura precisa que estourou o prazo e voltou depois ainda é aproveitada até esta idade do quadro.
    /// Depois disso o cartão já saiu da tela e o aviso só confundiria. `var` só para teste.
    var lateResultMaxAge: TimeInterval = 30
    /// Leitor degradado há mais que isso vira aviso ao motorista (leitura travada). Cobre o preciso que
    /// nunca volta. O preciso que volta tarde demais (`lateResultMaxAge`) avisa na hora, em `lateAccurate`,
    /// porque os dois relógios não têm a mesma origem (quadro x abandono) e entre eles sobraria um vão.
    var stuckAlertAfter: TimeInterval = 20
    /// De quanto em quanto tempo o quadro em espera confere se o modo preciso voltou.
    var retryInterval: TimeInterval = 3

    /// App em primeiro plano = pausa. Chamado pelo MonitorController a partir do scenePhase.
    func setPaused(_ value: Bool) {
        let recheck: Bool = lock.withLock {
            paused = value
            if value { clearPendingLocked() }
            guard !value, stuckCheckDeferred else { return false }
            stuckCheckDeferred = false
            return true
        }
        if recheck { scheduleStuckCheck(after: 0.5) }
    }

    /// Chamado na fila de captura. Precisa ser barato: o trabalho pesado vai para `queue`.
    func ingest(_ pixelBuffer: CVPixelBuffer) {
        let signature = Self.lumaSignature(pixelBuffer)
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        guard !paused else { return }
        if !formatReported {
            formatReported = true
            onMetric?(.bufferFormat(Self.formatDescription(pixelBuffer)))
        }

        let changed = Self.meanDiff(signature, lastSignature) >= changeThreshold
        let forced = now.timeIntervalSince(lastOCR) >= forceInterval
        guard changed || forced else {
            // Dígito trocado no mesmo layout pode não chegar ao limiar. Se nenhum outro quadro vier, este é o último
            // estado da tela. Não toma o lugar de quadro que mudou nem do que espera o modo preciso.
            guard pending == nil || pendingIsHeld else { return }
            pending = keepable(pixelBuffer)
            pendingSignature = signature
            pendingAt = now
            pendingIsHeld = true
            scheduleFlushLocked(after: max(0.1, forceInterval - now.timeIntervalSince(lastOCR)))
            return
        }

        if busy || now.timeIntervalSince(lastOCR) < minInterval {
            pending = keepable(pixelBuffer)       // guarda só o mais recente
            pendingSignature = signature
            pendingAt = now
            pendingIsRetry = false
            pendingIsHeld = false
            scheduleFlushLocked(after: max(0.1, minInterval - now.timeIntervalSince(lastOCR)))
            return
        }
        // Quadro novo lido na hora: um quadro antigo em espera perde o sentido (a tela mudou).
        clearPendingLocked()
        startLocked(keepable(pixelBuffer), signature: signature, at: now, frameAt: now)
    }

    func reset() {
        lock.withLock {
            lastSignature = []
            recentOffers = [:]
            lastOCR = .distantPast
            clearPendingLocked()
            consensus = OfferConsensus()
            formatReported = false
            stuckReported = false
            stuckCheckScheduled = false      // timer de outra sessão não mexe nesta flag (ver armStuckCheck)
            stuckCheckDeferred = false
            newestDeliveredFrameAt = .distantPast
            newestScreenAt = .distantPast
            epoch &+= 1
        }
    }

    // MARK: - Execução (sempre com `lock` tomado)

    /// `frameAt` = quando o quadro chegou, para medir o tempo até a oferta sair.
    private func startLocked(_ pixelBuffer: CVPixelBuffer, signature: [UInt8], at now: Date, frameAt: Date) {
        busy = true
        lastOCR = now
        lastSignature = signature
        let epoch = self.epoch
        queue.async { [weak self] in self?.runOCR(pixelBuffer, signature: signature, frameAt: frameAt, epoch: epoch) }
    }

    private func clearPendingLocked() {
        pending = nil
        pendingIsRetry = false
        pendingIsHeld = false
    }

    private func scheduleFlushLocked(after delay: TimeInterval) {
        let due = Date().addingTimeInterval(delay)
        guard !flushScheduled || due < flushDue.addingTimeInterval(-0.01) else { return }
        flushScheduled = true
        flushDue = due
        flushToken &+= 1
        let token = flushToken
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.flush(token) }
    }

    private func flush(_ token: Int) {
        var dropped = false
        var waiting = false
        lock.withLock {
            guard token == flushToken else { return }
            flushScheduled = false
            guard !paused, let buffer = pending else { return }
            let now = Date()
            if pendingIsRetry {
                // Quadro que o modo preciso ainda não leu. Espera ele voltar, sem reler pelo rápido,
                // e desiste quando o quadro fica velho demais para o aviso servir.
                if now.timeIntervalSince(pendingAt) > lateResultMaxAge {
                    clearPendingLocked()
                    dropped = true
                    return
                }
                if accurateUnavailable() {
                    waiting = true
                    scheduleFlushLocked(after: retryInterval)
                    return
                }
            }
            let interval = pendingIsHeld ? forceInterval : minInterval
            if busy || now.timeIntervalSince(lastOCR) < interval {
                scheduleFlushLocked(after: max(0.1, interval - now.timeIntervalSince(lastOCR)))
                return
            }
            clearPendingLocked()
            startLocked(buffer, signature: pendingSignature, at: now, frameAt: pendingAt)
        }
        if dropped { onMetric?(.ocrFallback("quadro em espera descartado por idade")) }
        if waiting { scheduleStuckCheck() }
    }

    private func runOCR(_ pixelBuffer: CVPixelBuffer, signature: [UInt8], frameAt: Date, epoch: Int) {
        // true = o modo preciso não chegou a ler ESTE quadro (aquecendo, ou preso em outro pedido).
        // O quadro volta para a espera: com a tela parada o SCStream não manda outro, e no `c83d000`
        // ele seria lido pelo preciso assim que a fila andasse.
        var retry = false
        defer {
            lock.withLock {
                busy = false
                if retry, !paused, epoch == self.epoch, pending == nil || pendingIsRetry,
                   Date().timeIntervalSince(frameAt) <= lateResultMaxAge {
                    pending = pixelBuffer
                    pendingSignature = signature
                    pendingAt = frameAt
                    pendingIsRetry = true
                }
                if pending != nil {
                    let held = max(0.1, forceInterval - Date().timeIntervalSince(lastOCR))
                    scheduleFlushLocked(after: pendingIsHeld ? held : pendingIsRetry ? retryInterval : minInterval)
                }
            }
            if retry { scheduleStuckCheck(epoch: epoch) }
            onRunFinished?()
        }
        onMetric?(.ocrRun)
        let reading: OCRService.Reading
        do {
            reading = try readFrame(pixelBuffer) { [weak self] late in
                self?.lateAccurate(late, frameAt: frameAt, epoch: epoch)
            }
        } catch OCRService.OCRError.warmingUp {
            onMetric?(.ocrFallback("adiada, aquecimento em curso"))
            retry = true
            return
        } catch {
            guard isLive(epoch) else { return }
            onMetric?(.ocrFailure)
            onMetric?(.ocrError(OCRService.errorLabel(error)))
            reportStuck(stuckFor: degradedSeconds(), epoch: epoch)
            scheduleStuckCheck(epoch: epoch)
            return
        }
        // A leitura pode levar até 20 s: se o motorista tocou Parar ou abriu o app nesse meio, o resultado
        // não avisa, não alerta e não grava (o reset já limpou a deduplicação).
        // A conferência abaixo só poupa trabalho: o reset pode chegar entre ela e o aviso, por isso
        // `reportStuck` e `process` conferem a sessão de novo no mesmo bloco em que decidem.
        guard isLive(epoch) else { return }
        reportStuck(stuckFor: degradedSeconds(), epoch: epoch)
        if let fallback = reading.fallback {
            onMetric?(.ocrFallback(fallback.rawValue))
            if let detail = reading.fallbackDetail { onMetric?(.ocrError(detail)) }
            switch fallback {
            case .accurateStuck: retry = true
            case .timeout: scheduleStuckCheck(epoch: epoch)   // o preciso deste quadro ficou em voo: vigiar sem depender de quadro novo
            case .error, .empty: break
            }
        }
        process(reading, frameAt: frameAt, epoch: epoch)
    }

    /// A oferta ainda é da sessão em curso? Entre `onOffer` e a main thread há um salto, e o Parar pode
    /// entrar no meio. Chamado na main, a mesma thread do `reset()` do Parar, não sobra vão.
    func isCurrentSession(_ epoch: Int?) -> Bool {
        lock.withLock { epoch == nil || epoch == self.epoch }
    }

    private func isLive(_ epoch: Int) -> Bool {
        lock.withLock { isLiveLocked(epoch) }
    }

    /// `epoch` nil = não confere (teste). Só com `lock` tomado.
    private func isLiveLocked(_ epoch: Int?) -> Bool {
        (epoch == nil || epoch == self.epoch) && !paused
    }

    /// Confere o estado degradado por relógio, porque com a tela parada não chega quadro para disparar
    /// `runOCR`. No máximo uma verificação armada por vez.
    /// `epoch` = sessão de quem pede. Pedido de uma leitura que voltou depois do Parar não arma nada na
    /// sessão seguinte. nil = sessão atual.
    private func scheduleStuckCheck(after delay: TimeInterval? = nil, epoch requester: Int? = nil) {
        // Marca e lê a sessão no mesmo bloco: um reset entre os dois deixaria a flag da sessão nova
        // zerada com um timer já armado para ela, e a próxima chamada armaria um segundo.
        let armEpoch: Int? = lock.withLock {
            if let requester, requester != epoch { return nil }
            guard !stuckCheckScheduled else { return nil }
            stuckCheckScheduled = true
            return epoch
        }
        if let armEpoch { armStuckCheck(after: delay ?? stuckAlertAfter + 0.5, epoch: armEpoch) }
    }

    private func armStuckCheck(after delay: TimeInterval, epoch: Int) {
        timers.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let stuckFor = self.degradedSeconds()
            // Sessão, pausa, alerta, adiamento e flag decididos num bloco só: uma pausa ou volta entre
            // decidir e limpar perderia a verificação.
            enum Step { case stale, done, fire, rearm(TimeInterval) }
            let step: Step = self.lock.withLock {
                guard self.epoch == epoch else { return .stale }   // a flag já foi zerada no reset
                guard !self.paused else {
                    // Pausado não alerta, mas a verificação não se perde: volta no setPaused(false).
                    self.stuckCheckScheduled = false
                    self.stuckCheckDeferred = true
                    return .done
                }
                guard let stuckFor else {
                    self.stuckReported = false                      // leitor voltou: rearma o alerta
                    self.stuckCheckScheduled = false
                    return .done
                }
                if stuckFor < self.stuckAlertAfter { return .rearm(self.stuckAlertAfter - stuckFor + 0.5) }
                self.stuckCheckScheduled = false
                guard !self.stuckReported else { return .done }
                self.stuckReported = true
                return .fire
            }
            switch step {
            case .stale, .done: break
            case .fire: self.announceStuck()
            case .rearm(let delay): self.armStuckCheck(after: delay, epoch: epoch)
            }
        }
    }

    /// `.accurate` que estourou o prazo e voltou depois (chamado na fila do Vision). Sem isto, um
    /// `.accurate` lento e correto nunca avisaria: a reserva `.fast` fica em sombra.
    /// `epoch` nil = não confere (teste). Com valor, resultado de sessão anterior ou com o app pausado é ignorado.
    func lateAccurate(_ reading: OCRService.Reading, frameAt: Date, now: Date = Date(), epoch: Int? = nil) {
        guard lock.withLock({ isLiveLocked(epoch) }) else { return }
        guard now.timeIntervalSince(frameAt) <= lateResultMaxAge else {
            onMetric?(.ocrFallback("preciso atrasado, descartado por idade"))
            // O preciso levou mais que a vida útil do cartão. Só avisa se havia oferta no quadro: a maioria
            // das leituras é mapa ou tela inicial, e aí não se perdeu nada.
            var rejection: String?
            if OfferParser.parse(lines: reading.lines, rejection: &rejection) != nil {
                reportStuck(stuckFor: .infinity, epoch: epoch)
            }
            return
        }
        onMetric?(.ocrFallback("preciso atrasado, aproveitado"))
        process(reading, frameAt: frameAt, epoch: epoch)
    }

    /// Da leitura até a oferta. Pode rodar na fila do OCR e na do Vision ao mesmo tempo: o estado
    /// compartilhado (consenso e deduplicação) é tocado só com `lock`.
    /// `epoch` nil = não confere (teste). Com valor, leitura de sessão encerrada ou com o app pausado não
    /// entra no consenso nem avisa, conferido no mesmo bloco que decide (o Parar pode chegar a qualquer hora).
    func process(_ reading: OCRService.Reading, frameAt: Date, epoch: Int? = nil, now: Date = Date()) {
        if let seconds = reading.visionSeconds { onMetric?(.ocrDuration(seconds: seconds, level: reading.level.rawValue)) }
        let (lines, replaced) = Homoglyphs.fold(reading.lines)
        if replaced > 0 { onMetric?(.homoglyphs(replaced)) }
        let text = lines.joined(separator: "\n")
        // O parser já descarta linhas do próprio app (banner de notificação). Ver OfferParser.isOwnLine.
        var rejection: String?
        let parsed = OfferParser.parse(lines: lines, rejection: &rejection)
        let fast = reading.level == .fast
        let prefix = fast ? "[modo rápido, só medido, não avisa]\n" : ""
        onDebugText?(prefix + (rejection.map { "[descartado: \($0)]\n" + text } ?? text))
        // Antes da deduplicação: o cartão de aceite repete tarifa e distância da oferta já avisada.
        if !fast, isCurrentAndNewest(frameAt, epoch: epoch) {
            var screen = Screen(navigation: NavigationParser.read(lines),
                                acceptedOffer: NavigationParser.isAcceptedCard(lines) ? parsed : nil,
                                phrases: ScreenVocabulary.phrases(in: lines), at: frameAt, epoch: epoch)
            if case .list(let cards)? = LalamoveParser.read(lines) { screen.lalamoveCards = cards }
            if screen.navigation != nil || screen.acceptedOffer != nil || !screen.phrases.isEmpty
                || !screen.lalamoveCards.isEmpty { onScreen?(screen) }
        }
        guard let offer = parsed else { onMetric?(.rejection(rejection)); return }
        // Leitura do modo rápido fica em sombra: ele troca 1 por 7 e vírgula, e número errado no aviso é
        // pior que aviso atrasado (AGENTS.md: não inventar tempo nem distância). Não entra no consenso nem
        // na deduplicação. O aviso vem do modo preciso: na releitura seguinte ou, se ele só estourou o
        // prazo, quando voltar (`lateAccurate`). Com o preciso travado de vez, sai "Leitura travada".
        guard !fast else { onMetric?(.ocrFallback("oferta lida só pelo rápido, não avisada")); return }
        // Sombra: toda leitura válida entra no consenso ANTES da deduplicação, senão a releitura some.
        let outcome: OfferConsensus.Outcome? = lock.withLock {
            isLiveLocked(epoch) ? consensus.observe(signature: offer.signature, at: Date()) : nil
        }
        guard let outcome else { return }
        onMetric?(.consensus(outcome))
        // Quadro mais velho que uma oferta já avisada (leitura atrasada ou relida) não avisa. Conferir,
        // deduplicar e marcar num bloco só, porque esta função roda em duas filas ao mesmo tempo.
        enum Verdict { case dead, stale, repeated, reoffer, deliver }
        let button = offer.isLalamove ? nil : OfferParser.uberButton(in: lines)
        let verdict: Verdict = lock.withLock {
            if !isLiveLocked(epoch) { return .dead }
            if frameAt < newestDeliveredFrameAt { return .stale }
            recentOffers = recentOffers.filter { now.timeIntervalSince($0.value.at) < dedupeWindow }
            if var seen = recentOffers[offer.signature] {
                // O pedido da Lalamove fica aberto o tempo que o motorista quiser. Enquanto está na tela, é o mesmo aviso.
                if offer.isLalamove { seen.at = now }
                // A corrida do Radar que volta como "Exclusivo" é uma chamada nova para o motorista (visto na tela em
                // 23/12/2026). Uma vez só: depois de "Aceitar", o botão guardado não volta atrás.
                let turned = seen.button == .interest && button == .accept
                if turned {
                    seen.at = now
                    newestDeliveredFrameAt = max(newestDeliveredFrameAt, frameAt)
                }
                if seen.button != .accept { seen.button = button ?? seen.button }
                recentOffers[offer.signature] = seen
                return turned ? .reoffer : .repeated
            }
            recentOffers[offer.signature] = (now, button)
            newestDeliveredFrameAt = max(newestDeliveredFrameAt, frameAt)
            return .deliver
        }
        switch verdict {
        case .dead: return
        case .stale: onMetric?(.ocrFallback("oferta de quadro anterior a outra já avisada")); return
        case .repeated: onMetric?(.offerRepeated); return
        case .reoffer:
            onOffer?(Output(offer: offer, rawText: text, epoch: epoch, isReoffer: true))
            onMetric?(.ride("mesma oferta com Aceitar, avisada de novo"))
            return
        case .deliver: break
        }
        onOffer?(Output(offer: offer, rawText: text, epoch: epoch))
        onMetric?(.offerDelivered(latency: Date().timeIntervalSince(frameAt),
                                  minNumberConfidence: reading.minNumberConfidence))
    }

    /// Leitura atrasada não pode contar a corrida de trás para frente.
    private func isCurrentAndNewest(_ frameAt: Date, epoch: Int?) -> Bool {
        lock.withLock {
            guard isLiveLocked(epoch), frameAt >= newestScreenAt else { return false }
            newestScreenAt = frameAt
            return true
        }
    }

    /// Avisa uma vez quando o leitor está degradado há mais de `stuckAlertAfter`. Rearma quando volta.
    /// `epoch` nil = não confere (teste). Com valor, sessão encerrada não mexe em nada e app pausado não
    /// alerta. A volta do leitor (nil) ainda rearma com o app pausado: a pausa não zera o episódio, e sem
    /// isso a próxima degradação depois de voltar ao Uber ficaria sem aviso.
    func reportStuck(stuckFor: TimeInterval?, epoch: Int? = nil) {
        let fire: Bool = lock.withLock {
            guard epoch == nil || epoch == self.epoch else { return false }
            guard let stuckFor else { stuckReported = false; return false }
            guard !paused, stuckFor >= stuckAlertAfter, !stuckReported else { return false }
            stuckReported = true
            return true
        }
        if fire { announceStuck() }
    }

    private func announceStuck() {
        onMetric?(.ocrFallback("leitor travado, motorista avisado"))
        onOCRStuck?()
    }

    // MARK: - Cópia do quadro

    /// O SCStream reaproveita poucos buffers (a documentação do macOS fala em três por padrão, a do iOS não diz).
    /// Quadro em espera ou em leitura fica conosco por segundos, então guardamos uma cópia e devolvemos o dele na hora.
    /// São no máximo dois por segundo. Se a cópia falhar, usa o original, porque ler vale mais que poupar buffer, e conta
    /// no diagnóstico.
    private func keepable(_ source: CVPixelBuffer) -> CVPixelBuffer {
        if let copy = Self.ownCopy(source) { return copy }
        onMetric?(.ocrFallback("cópia do quadro falhou"))
        return source
    }

    static func ownCopy(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, CVPixelBufferGetWidth(source), CVPixelBufferGetHeight(source),
                            CVPixelBufferGetPixelFormatType(source), attributes, &made)
        guard let copy = made, CVPixelBufferGetPlaneCount(copy) == CVPixelBufferGetPlaneCount(source) else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(copy, [])
        defer {
            CVPixelBufferUnlockBaseAddress(copy, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        func rows(_ from: UnsafeMutableRawPointer?, _ fromStride: Int, _ to: UnsafeMutableRawPointer?, _ toStride: Int,
                  _ count: Int) -> Bool {
            guard let from, let to else { return false }
            let bytes = min(fromStride, toStride)
            for row in 0..<count { memcpy(to + row * toStride, from + row * fromStride, bytes) }
            return true
        }
        if CVPixelBufferIsPlanar(source) {
            for plane in 0..<CVPixelBufferGetPlaneCount(source) {
                guard CVPixelBufferGetHeightOfPlane(copy, plane) == CVPixelBufferGetHeightOfPlane(source, plane),
                      CVPixelBufferGetWidthOfPlane(copy, plane) == CVPixelBufferGetWidthOfPlane(source, plane),
                      rows(CVPixelBufferGetBaseAddressOfPlane(source, plane), CVPixelBufferGetBytesPerRowOfPlane(source, plane),
                           CVPixelBufferGetBaseAddressOfPlane(copy, plane), CVPixelBufferGetBytesPerRowOfPlane(copy, plane),
                           CVPixelBufferGetHeightOfPlane(source, plane)) else { return nil }
            }
        } else {
            guard rows(CVPixelBufferGetBaseAddress(source), CVPixelBufferGetBytesPerRow(source),
                       CVPixelBufferGetBaseAddress(copy), CVPixelBufferGetBytesPerRow(copy),
                       CVPixelBufferGetHeight(source)) else { return nil }
        }
        CVBufferPropagateAttachments(source, copy)          // matriz de cor do YUV
        return copy
    }

    // MARK: - Detecção de mudança

    /// Onde está o Y dentro de um pixel: tamanho do pixel no plano lido e deslocamento do byte usado.
    struct LumaLayout: Equatable {
        let bytesPerPixel: Int
        /// Byte usado: o Y de 8 bits, o byte alto do Y de 16 bits (little-endian) ou, no BGRA, 0 (B, G, R em 0..2).
        let byteOffset: Int
        let isBGRA: Bool
    }

    /// Tamanho do pixel vem do formato, nunca de `bytesPerRow / width`: a linha pode ter padding de
    /// alinhamento e a divisão dá o tamanho errado quando o padding passa de um pixel inteiro
    /// (ex.: plano Y de largura 30 com linha de 64 bytes dá 2 e lê pixels deslocados).
    static func lumaLayout(for format: OSType, planar: Bool) -> LumaLayout? {
        switch format {
        case kCVPixelFormatType_32BGRA:
            return LumaLayout(bytesPerPixel: 4, byteOffset: 0, isBGRA: true)
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_444YpCbCr8BiPlanarFullRange:
            return LumaLayout(bytesPerPixel: 1, byteOffset: 0, isBGRA: false)
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_444YpCbCr10BiPlanarFullRange:
            return LumaLayout(bytesPerPixel: 2, byteOffset: 1, isBGRA: false)
        default:
            return nil
        }
    }

    /// Formato planar fora da lista (o do iOS 27 ainda não foi lido da telemetria): mantém o
    /// comportamento antigo, mas limitado a Y de 1 ou 2 bytes, para não piorar o que já funciona.
    static func fallbackPlanarLayout(bytesPerRow: Int, width: Int) -> LumaLayout {
        let bytes = min(2, max(1, bytesPerRow / max(width, 1)))
        return LumaLayout(bytesPerPixel: bytes, byteOffset: bytes - 1, isBGRA: false)
    }

    /// Amostra uma grade de pixels e guarda a luminância. Custa microssegundos, não exige cópia do frame.
    /// No iOS o SCStream não deixa escolher o formato (sem `pixelFormat`), então aceita YUV bi-planar de
    /// 8 e 10 bits (lê o plano Y) e BGRA. Planar desconhecido usa `fallbackPlanarLayout`; contínuo
    /// desconhecido fica sem assinatura, como antes. Serve só para detectar mudança na tela.
    static func lumaSignature(_ buffer: CVPixelBuffer, cols: Int = 24, rows: Int = 48) -> [UInt8] {
        let planar = CVPixelBufferIsPlanar(buffer)
        let known = lumaLayout(for: CVPixelBufferGetPixelFormatType(buffer), planar: planar)
        guard known != nil || planar else { return [] }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let baseAddress = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer)
        guard let base = baseAddress else { return [] }
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, 0) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, 0) : CVPixelBufferGetHeight(buffer)
        // Passo real da linha, com o padding. Nunca width × bytes por pixel.
        let bytesPerRow = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0 else { return [] }
        let layout = known ?? fallbackPlanarLayout(bytesPerRow: bytesPerRow, width: width)
        guard bytesPerRow >= width * layout.bytesPerPixel else { return [] }
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](); out.reserveCapacity(cols * rows)
        for r in 0..<rows {
            let y = min(height - 1, (r * height + height / 2) / rows)
            for c in 0..<cols {
                let x = min(width - 1, (c * width + width / 2) / cols)
                let p = ptr + y * bytesPerRow + x * layout.bytesPerPixel
                if layout.isBGRA {
                    out.append(UInt8((29 * Int(p[0]) + 150 * Int(p[1]) + 77 * Int(p[2])) >> 8))
                } else {
                    out.append(p[layout.byteOffset])
                }
            }
        }
        return out
    }

    /// "420f planar, largura 590, linha 640". Mede a pendência do padding: linha maior que largura × bytes.
    static func formatDescription(_ buffer: CVPixelBuffer) -> String {
        let type = CVPixelBufferGetPixelFormatType(buffer)
        let fourCC = String(bytes: [24, 16, 8, 0].map { UInt8((type >> $0) & 0xFF) }, encoding: .ascii) ?? "\(type)"
        let planar = CVPixelBufferIsPlanar(buffer)
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, 0) : CVPixelBufferGetWidth(buffer)
        let bytesPerRow = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        return "\(fourCC) \(planar ? "planar" : "contínuo"), largura \(width), linha \(bytesPerRow)"
    }

    static func meanDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }   // primeiro frame sempre conta como mudança
        var sum = 0
        for i in a.indices { sum += abs(Int(a[i]) - Int(b[i])) }
        return Double(sum) / Double(a.count)
    }
}
