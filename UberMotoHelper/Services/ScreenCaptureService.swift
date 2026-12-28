import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import UIKit

#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif

/// O que o MonitorController usa da captura. Existe para testar queda e religamento sem ScreenCaptureKit.
protocol CaptureControlling: AnyObject {
    var onFrame: (@Sendable (CVPixelBuffer) -> Void)? { get set }
    var onStateChange: (@MainActor (ScreenCaptureService.State) -> Void)? { get set }
    var onCaptureLost: (@MainActor (_ afterResume: Bool, _ byUser: Bool) -> Void)? { get set }
    var onCaptureError: (@MainActor (CaptureFailure.Moment, _ domain: String, _ code: Int) -> Void)? { get set }
    var onFrameStats: (@Sendable (ScreenCaptureService.FrameStats) -> Void)? { get set }
    @MainActor var canResume: Bool { get }
    @MainActor var isResuming: Bool { get }
    @MainActor func start()
    @MainActor func stop()
    @MainActor @discardableResult func resume() -> Bool
}

/// Captura de tela no próprio processo (iOS 27, sem Broadcast Upload Extension).
///
/// Fluxo: present() mostra o SCContentSharingPicker do sistema -> o usuário escolhe a tela inteira ->
/// o observer recebe o SCContentFilter -> criamos o SCStream com fps baixo -> cada frame vai para `onFrame`.
///
/// Primeiro build com Xcode 27 (07/12/2026) mostrou que no iOS NÃO existem `minimumFrameInterval`,
/// `pixelFormat`, `queueDepth` (SCStreamConfiguration) nem `updateContentFilter` (SCStream).
/// Por isso o fps é limitado aqui mesmo (FrameThrottle) e o formato do frame é o padrão do sistema:
/// FrameProcessor.lumaSignature aceita BGRA e YUV planar.
final class ScreenCaptureService: NSObject, CaptureControlling, @unchecked Sendable {

    enum State: Equatable { case idle, picking, running, failed(String) }

    /// Chamado na fila de captura (fora da main thread) com o frame no formato padrão do sistema.
    var onFrame: (@Sendable (CVPixelBuffer) -> Void)?
    /// Chamado na main thread quando o estado muda.
    var onStateChange: (@MainActor (State) -> Void)?
    /// Chamado na main thread quando a captura cai sem o usuário ter pedido stop() (tela bloqueada,
    /// sistema encerrou o stream) ou quando uma tentativa de `resume()` falha (`afterResume` = true).
    /// `byUser` = a pessoa encerrou pelo controle do sistema.
    var onCaptureLost: (@MainActor (_ afterResume: Bool, _ byUser: Bool) -> Void)?
    /// Todo erro do sistema na captura, para a telemetria. Chamado na main thread.
    var onCaptureError: (@MainActor (CaptureFailure.Moment, _ domain: String, _ code: Int) -> Void)?

    /// Lote de contagem de quadros para a telemetria, chamado na fila de captura a cada `statsInterval`
    /// e quando o stream para. Conta TODOS os quadros, antes do filtro de quadro completo.
    struct FrameStats: Sendable {
        var complete = 0, idle = 0, other = 0
        /// Maior intervalo entre dois quadros quaisquer, e entre dois quadros completos, em segundos.
        var longestGapAny: Double = 0, longestGapComplete: Double = 0
    }
    var onFrameStats: (@Sendable (FrameStats) -> Void)?

    private let sampleQueue = DispatchQueue(label: "ubermoto.capture", qos: .userInitiated)
    /// Até 2 frames por segundo seguem para o processador. Só lido e escrito na sampleQueue (serial).
    private var throttle = FrameThrottle<CVPixelBuffer>(gap: 0.5)
    // Telemetria, só na sampleQueue. 0 = ainda sem quadro nesta subida do stream.
    private let statsInterval: CFTimeInterval = 10
    private var stats = FrameStats()
    private var statsSince: CFTimeInterval = 0
    private var lastAnyFrameAt: CFTimeInterval = 0
    private var lastCompleteFrameAt: CFTimeInterval = 0
    /// Stream cujos quadros entram na contagem. Quadro atrasado de stream velho não conta.
    private var statsStream: ObjectIdentifier?

    #if canImport(ScreenCaptureKit)
    // Estado só tocado na main thread. Os callbacks do picker e do stream chegam em outras threads
    // e pulam para a main antes de mexer aqui, o que serializa start, stop e criação do stream.
    @MainActor private var stream: SCStream?
    @MainActor private var wantsCapture = false   // falso depois de stop(): callback atrasado não liga stream
    @MainActor private var nativeSize = CGSize(width: 1179, height: 2556)
    /// Sobe a cada start/stop. Resultado assíncrono de uma geração antiga é ignorado
    /// (stop seguido de start rápido não mostra falha velha por cima do estado novo).
    @MainActor private var generation = 0
    /// Último filtro escolhido no seletor. Guardado para religar depois do bloqueio sem abrir o seletor de novo.
    /// No iOS 27.4 o `replayd` recusou filtro de tela inteira já usado ("consumed or expired", registro de 22/12/2026)
    /// e as 19 tentativas de 10 a 14/12 falharam. A tentativa fica porque falha rápido e o seletor vem em seguida.
    @MainActor private var lastFilter: SCContentFilter?
    /// Verdadeiro enquanto um resume() está tentando subir o stream.
    @MainActor private var resuming = false
    /// Uma escolha no seletor pode chegar duas vezes, e o filtro só serve para uma subida.
    @MainActor private var startGate = StartGate()

    @MainActor var isResuming: Bool { resuming && stream != nil }

    /// Dá para tentar religar sem o seletor: o usuário não pediu stop, não há stream e já houve um filtro.
    @MainActor var canResume: Bool { wantsCapture && stream == nil && lastFilter != nil }

    /// Recria o stream com o último filtro. Devolve false se não há o que religar.
    @MainActor
    @discardableResult
    func resume() -> Bool {
        guard canResume, let filter = lastFilter else { return false }
        startGate.reset()
        guard let ticket = startGate.begin() else { return false }
        generation += 1
        resuming = true
        startStream(with: filter, ticket: ticket)
        return true
    }

    @MainActor
    func start() {
        nativeSize = UIScreen.main.nativeBounds.size
        generation += 1
        // Só há stream aqui se um religamento ainda está subindo. O seletor manda: sem largar esse stream,
        // cancelar o seletor deixaria o app parado em "escolhendo".
        if let current = stream {
            stream = nil
            sampleQueue.async { [weak self] in self?.flushStats(closing: true) }
            Task { try? await current.stopCapture() }
        }
        wantsCapture = true
        resuming = false
        startGate.reset()
        let picker = SCContentSharingPicker.shared
        // No iPhone o picker já compartilha a tela inteira. `allowedPickerModes`/.singleDisplay só existe
        // no macOS segundo a doc da Apple, e o sample oficial de iOS não configura modo, então não mexemos.
        picker.remove(self)                             // cancelar e iniciar de novo não pode registrar duas vezes
        picker.add(self)
        picker.isActive = true                          // manter ativo enquanto captura (evita parar ao voltar do picker)
        onStateChange?(.picking)
        picker.present()
    }

    @MainActor
    func stop() {
        generation += 1
        wantsCapture = false
        resuming = false
        startGate.reset()
        lastFilter = nil
        let current = stream
        stream = nil
        if current != nil { sampleQueue.async { [weak self] in self?.flushStats(closing: true) } }
        Task { try? await current?.stopCapture() }
        SCContentSharingPicker.shared.remove(self)
        SCContentSharingPicker.shared.isActive = false
        onStateChange?(.idle)
    }

    @MainActor
    private func startStream(with filter: SCContentFilter, ticket: Int) {
        guard wantsCapture, stream == nil, startGate.holds(ticket) else {
            startGate.finish(ticket)
            return
        }
        let config = SCStreamConfiguration()
        // Metade da resolução nativa basta para o OCR do cartão e corta CPU/bateria pela metade.
        config.width = Int(nativeSize.width / 2)
        config.height = Int(nativeSize.height / 2)

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        let isResume = resuming
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        } catch {
            startGate.finish(ticket)
            resuming = false
            report(error, at: isResume ? .resume : .start)
            onStateChange?(.failed("Não consegui ligar a saída de vídeo: \(error.localizedDescription)"))
            if isResume { onCaptureLost?(true, false) }
            return
        }
        self.stream = stream
        // Enfileirado na sampleQueue antes do startCapture, então roda antes do primeiro quadro deste stream.
        let streamID = ObjectIdentifier(stream)
        sampleQueue.async { [weak self] in self?.beginStats(for: streamID) }
        let myGeneration = generation
        Task { @MainActor in
            defer { self.startGate.finish(ticket) }
            do {
                try await stream.startCapture()
                // stop() (ou stop + start) pode ter acontecido enquanto o startCapture rodava.
                guard self.generation == myGeneration, self.wantsCapture, self.stream === stream else {
                    try? await stream.stopCapture()
                    return
                }
                self.resuming = false
                self.onStateChange?(.running)
            } catch {
                // Se didStop já tratou este stream, não registrar nem agendar outra queda.
                guard self.stream === stream else { return }
                self.stream = nil
                // Falha de uma geração antiga não interessa: o estado atual é de outro start ou de um stop.
                guard self.generation == myGeneration, self.wantsCapture else { return }
                self.resuming = false
                self.report(error, at: isResume ? .resume : .start)
                self.onStateChange?(.failed("A captura não iniciou: \(error.localizedDescription)"))
                if isResume { self.onCaptureLost?(true, false) }
            }
        }
    }

    @MainActor
    private func streamDidStop(_ stream: SCStream, error: Error) {
        guard self.stream === stream else { return }
        self.stream = nil
        sampleQueue.async { [weak self] in self?.flushStats(closing: true) }
        // -3824 = missingBackgroundMode: falta "screen-capture" em UIBackgroundModes.
        // Apagar ou bloquear a tela derruba o stream, e o erro que chega é o -3817, o mesmo da parada pelo controle do
        // sistema (registro de 22/12/2026). O iOS não deixa evitar, e religar exige nova escolha no seletor.
        let failure = error as NSError
        let byUser = CaptureFailure.isUserStop(domain: failure.domain, code: failure.code)
        let duringResume = resuming
        resuming = false
        report(error, at: duringResume ? .resume : .drop)
        if byUser {
            onCaptureLost?(false, true)
        } else if wantsCapture {
            onStateChange?(.failed("Captura interrompida. Se não voltar, toque em Iniciar."))
            onCaptureLost?(duringResume, false)
        }
    }

    @MainActor
    private func report(_ error: Error, at moment: CaptureFailure.Moment) {
        let failure = error as NSError
        onCaptureError?(moment, failure.domain, failure.code)
    }

    private func report(_ state: State) {
        Task { @MainActor in self.onStateChange?(state) }
    }
    #else
    // Simulador: o SDK do Simulator não traz ScreenCaptureKit.
    @MainActor func start() { onStateChange?(.failed("Captura de tela só funciona no iPhone real com iOS 27.")) }
    @MainActor func stop() { onStateChange?(.idle) }
    @MainActor var canResume: Bool { false }
    @MainActor var isResuming: Bool { false }
    @MainActor @discardableResult func resume() -> Bool { false }
    #endif
}

#if canImport(ScreenCaptureKit)
extension ScreenCaptureService: SCContentSharingPickerObserver {
    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        // No iOS não há updateContentFilter: se já havia stream, para e cria outro com o filtro novo.
        // A mesma escolha pode chegar duas vezes. A segunda não pode parar a captura que está subindo.
        Task { @MainActor in
            // Repetida que chega depois da subida: mesmo filtro, já em uso.
            if self.stream != nil, filter === self.lastFilter { return }
            guard self.wantsCapture, let ticket = self.startGate.begin() else { return }
            self.lastFilter = filter
            if let current = self.stream, stream == nil || current === stream {
                self.stream = nil
                try? await current.stopCapture()
            }
            self.startStream(with: filter, ticket: ticket)
        }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            if self.stream == nil { self.onStateChange?(.idle) }   // cancelar o picker não derruba captura ativa
        }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in self.report(error, at: .start) }
        report(.failed("O seletor de tela falhou: \(error.localizedDescription)"))
    }
}

extension ScreenCaptureService: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.streamDidStop(stream, error: error) }
    }
}

extension ScreenCaptureService: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        let status = frameStatus(sampleBuffer)
        let now = CACurrentMediaTime()
        if ObjectIdentifier(stream) == statsStream { countFrame(status, at: now) }
        guard status == .complete, let pixelBuffer = sampleBuffer.imageBuffer else { return }
        switch throttle.arrive(pixelBuffer, at: now) {
        case .forward:
            onFrame?(pixelBuffer)
        case .hold(wakeAfter: .some(let delay)):
            sampleQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let frame = self.throttle.wake(at: CACurrentMediaTime()) else { return }
                self.onFrame?(frame)
            }
        case .hold(wakeAfter: .none):
            break
        }
    }

    /// O SCStream manda frames "idle" quando nada mudou na tela. Só os completos têm imagem nova.
    private func frameStatus(_ sampleBuffer: CMSampleBuffer) -> SCFrameStatus? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int else { return nil }
        return SCFrameStatus(rawValue: raw)
    }

    // MARK: Telemetria (só na sampleQueue)

    private func countFrame(_ status: SCFrameStatus?, at now: CFTimeInterval) {
        if statsSince == 0 { statsSince = now }
        if lastAnyFrameAt > 0 { stats.longestGapAny = max(stats.longestGapAny, now - lastAnyFrameAt) }
        lastAnyFrameAt = now
        switch status {
        case .complete?:
            stats.complete += 1
            if lastCompleteFrameAt > 0 {
                stats.longestGapComplete = max(stats.longestGapComplete, now - lastCompleteFrameAt)
            }
            lastCompleteFrameAt = now
        case .idle?:
            stats.idle += 1
        default:
            stats.other += 1
        }
        if now - statsSince >= statsInterval { flushStats(closing: false) }
    }

    /// `closing` = o stream parou: o silêncio desde o último quadro também conta, e nenhum quadro
    /// conta mais até o próximo `beginStats`.
    private func flushStats(closing: Bool) {
        if closing {
            statsStream = nil
            throttle.clear()
        }
        let now = CACurrentMediaTime()
        if closing {
            if lastAnyFrameAt > 0 { stats.longestGapAny = max(stats.longestGapAny, now - lastAnyFrameAt) }
            if lastCompleteFrameAt > 0 { stats.longestGapComplete = max(stats.longestGapComplete, now - lastCompleteFrameAt) }
        }
        let batch = stats
        stats = FrameStats()
        statsSince = closing ? 0 : now
        if closing { lastAnyFrameAt = 0; lastCompleteFrameAt = 0 }
        if batch.complete + batch.idle + batch.other > 0 || batch.longestGapAny > 0 { onFrameStats?(batch) }
    }

    /// Stream novo: o intervalo até o primeiro quadro não é silêncio do stream anterior.
    private func beginStats(for streamID: ObjectIdentifier) {
        statsStream = streamID
        statsSince = 0
        lastAnyFrameAt = 0
        lastCompleteFrameAt = 0
    }
}
#endif
