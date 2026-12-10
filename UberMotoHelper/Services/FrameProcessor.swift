import CoreVideo
import Foundation

/// Decide quando um frame merece OCR e transforma o frame em oferta analisada.
///
/// Regras, para não queimar bateria e não perder oferta:
/// 1. pausado com o app em primeiro plano (a tela do próprio app tem R$ e km e viraria oferta falsa);
/// 2. OCR se a tela mudou (assinatura de luminância numa grade 24x48) OU se passou `forceInterval`
///    desde o último OCR (pega cartão novo com o mesmo layout, em que só os dígitos mudam);
/// 3. intervalo mínimo de 1,5 s entre OCRs e um OCR por vez. Frame que chega na janela fechada fica
///    guardado como pendente e é processado quando a janela abre, para o último estado da tela não se perder;
/// 4. a mesma oferta (mesma tarifa e km) não é entregue de novo por 60 s.
final class FrameProcessor: @unchecked Sendable {

    struct Output: Sendable {
        let offer: ParsedOffer
        let rawText: String
    }

    var onOffer: (@Sendable (Output) -> Void)?
    var onDebugText: (@Sendable (String) -> Void)?
    /// Telemetria (pesquisa de 10/12/2026). Só observa: nenhuma regra abaixo depende dela.
    var onMetric: (@Sendable (CaptureEvent) -> Void)?

    private let queue = DispatchQueue(label: "ubermoto.ocr", qos: .utility)
    private let lock = NSLock()
    // Tudo abaixo só é lido ou escrito com `lock`.
    private var busy = false
    private var paused = false
    private var lastOCR = Date.distantPast
    private var lastSignature: [UInt8] = []
    private var pending: CVPixelBuffer?
    private var pendingSignature: [UInt8] = []
    private var pendingAt = Date.distantPast
    private var flushScheduled = false
    private var recentOffers: [String: Date] = [:]
    /// Consenso 2 de 3 em sombra: só mede, não decide se a oferta é avisada.
    private var consensus = OfferConsensus()
    private var formatReported = false

    let minInterval: TimeInterval = 1.5
    let forceInterval: TimeInterval = 4.0
    let changeThreshold: Double = 6.0    // diferença média de luminância (0-255) para considerar "mudou"
    let dedupeWindow: TimeInterval = 60

    /// App em primeiro plano = pausa. Chamado pelo MonitorController a partir do scenePhase.
    func setPaused(_ value: Bool) {
        lock.withLock {
            paused = value
            if value { pending = nil }
        }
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
        guard changed || forced else { return }

        if busy || now.timeIntervalSince(lastOCR) < minInterval {
            pending = pixelBuffer                 // guarda só o mais recente; o SCStream recicla os outros
            pendingSignature = signature
            pendingAt = now
            scheduleFlushLocked(after: max(0.1, minInterval - now.timeIntervalSince(lastOCR)))
            return
        }
        startLocked(pixelBuffer, signature: signature, at: now, frameAt: now)
    }

    func reset() {
        lock.withLock {
            lastSignature = []
            recentOffers = [:]
            lastOCR = .distantPast
            pending = nil
            consensus = OfferConsensus()
            formatReported = false
        }
    }

    // MARK: - Execução (sempre com `lock` tomado)

    /// `frameAt` = quando o quadro chegou, para medir o tempo até a oferta sair.
    private func startLocked(_ pixelBuffer: CVPixelBuffer, signature: [UInt8], at now: Date, frameAt: Date) {
        busy = true
        lastOCR = now
        lastSignature = signature
        queue.async { [weak self] in self?.runOCR(pixelBuffer, frameAt: frameAt) }
    }

    private func scheduleFlushLocked(after delay: TimeInterval) {
        guard !flushScheduled else { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.flush() }
    }

    private func flush() {
        lock.withLock {
            flushScheduled = false
            guard !paused, let buffer = pending else { return }
            let now = Date()
            if busy || now.timeIntervalSince(lastOCR) < minInterval {
                scheduleFlushLocked(after: max(0.1, minInterval - now.timeIntervalSince(lastOCR)))
                return
            }
            pending = nil
            startLocked(buffer, signature: pendingSignature, at: now, frameAt: pendingAt)
        }
    }

    private func runOCR(_ pixelBuffer: CVPixelBuffer, frameAt: Date) {
        defer {
            lock.withLock {
                busy = false
                if pending != nil { scheduleFlushLocked(after: minInterval) }
            }
        }
        onMetric?(.ocrRun)
        guard let reading = try? OCRService.read(pixelBuffer) else { onMetric?(.ocrFailure); return }
        let lines = reading.lines
        let text = lines.joined(separator: "\n")
        // O parser já descarta linhas do próprio app (banner de notificação). Ver OfferParser.isOwnLine.
        var rejection: String?
        let parsed = OfferParser.parse(lines: lines, rejection: &rejection)
        onDebugText?(rejection.map { "[descartado: \($0)]\n" + text } ?? text)
        guard let offer = parsed else { onMetric?(.rejection(rejection)); return }
        // Sombra: toda leitura válida entra no consenso ANTES da deduplicação, senão a releitura some.
        let outcome = lock.withLock { consensus.observe(signature: offer.signature, at: Date()) }
        onMetric?(.consensus(outcome))
        guard isNew(offer) else { onMetric?(.offerRepeated); return }
        onOffer?(Output(offer: offer, rawText: text))
        onMetric?(.offerDelivered(latency: Date().timeIntervalSince(frameAt),
                                  minNumberConfidence: reading.minNumberConfidence))
    }

    private func isNew(_ offer: ParsedOffer) -> Bool {
        lock.withLock {
            let now = Date()
            recentOffers = recentOffers.filter { now.timeIntervalSince($0.value) < dedupeWindow }
            if recentOffers[offer.signature] != nil { return false }
            recentOffers[offer.signature] = now
            return true
        }
    }

    // MARK: - Detecção de mudança

    /// Amostra uma grade de pixels e guarda a luminância. Custa microssegundos, não exige cópia do frame.
    /// No iOS o SCStream não deixa escolher o formato (sem `pixelFormat`), então aceita os dois casos:
    /// YUV planar (lê o plano Y, 8 ou 16 bits) e BGRA de 4 bytes. Serve só para detectar mudança na tela.
    static func lumaSignature(_ buffer: CVPixelBuffer, cols: Int = 24, rows: Int = 48) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let planar = CVPixelBufferIsPlanar(buffer)
        let baseAddress = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer)
        guard let base = baseAddress else { return [] }
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, 0) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, 0) : CVPixelBufferGetHeight(buffer)
        let bytesPerRow = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0 else { return [] }
        let bytesPerPixel = max(1, bytesPerRow / width)
        guard planar || bytesPerPixel >= 4 else { return [] }   // formato desconhecido: sem assinatura
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](); out.reserveCapacity(cols * rows)
        for r in 0..<rows {
            let y = min(height - 1, (r * height + height / 2) / rows)
            for c in 0..<cols {
                let x = min(width - 1, (c * width + width / 2) / cols)
                let p = ptr + y * bytesPerRow + x * bytesPerPixel
                if planar {
                    out.append(p[bytesPerPixel - 1])          // Y de 8 bits, ou byte alto do Y de 16 bits
                } else {
                    out.append(UInt8((29 * Int(p[0]) + 150 * Int(p[1]) + 77 * Int(p[2])) >> 8))   // BGRA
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
