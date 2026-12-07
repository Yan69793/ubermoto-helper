import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import UIKit

#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif

/// Captura de tela no próprio processo (iOS 27, sem Broadcast Upload Extension).
///
/// Fluxo: present() mostra o SCContentSharingPicker do sistema -> o usuário escolhe a tela inteira ->
/// o observer recebe o SCContentFilter -> criamos o SCStream com fps baixo -> cada frame vai para `onFrame`.
///
/// Primeiro build com Xcode 27 (07/12/2026) mostrou que no iOS NÃO existem `minimumFrameInterval`,
/// `pixelFormat`, `queueDepth` (SCStreamConfiguration) nem `updateContentFilter` (SCStream).
/// Por isso o fps é limitado aqui mesmo (minFrameGap) e o formato do frame é o padrão do sistema:
/// FrameProcessor.lumaSignature aceita BGRA e YUV planar.
final class ScreenCaptureService: NSObject, @unchecked Sendable {

    enum State: Equatable { case idle, picking, running, failed(String) }

    /// Chamado na fila de captura (fora da main thread) com o frame no formato padrão do sistema.
    var onFrame: (@Sendable (CVPixelBuffer) -> Void)?
    /// Chamado na main thread quando o estado muda.
    var onStateChange: (@MainActor (State) -> Void)?

    private let sampleQueue = DispatchQueue(label: "ubermoto.capture", qos: .userInitiated)
    /// Até 2 frames por segundo seguem para o processador. Só lido e escrito na sampleQueue (serial).
    private let minFrameGap: CFTimeInterval = 0.5
    private var lastFrameTime: CFTimeInterval = 0

    #if canImport(ScreenCaptureKit)
    // Estado só tocado na main thread. Os callbacks do picker e do stream chegam em outras threads
    // e pulam para a main antes de mexer aqui, o que serializa start, stop e criação do stream.
    @MainActor private var stream: SCStream?
    @MainActor private var wantsCapture = false   // falso depois de stop(): callback atrasado não liga stream
    @MainActor private var nativeSize = CGSize(width: 1179, height: 2556)
    /// Sobe a cada start/stop. Resultado assíncrono de uma geração antiga é ignorado
    /// (stop seguido de start rápido não mostra falha velha por cima do estado novo).
    @MainActor private var generation = 0

    @MainActor
    func start() {
        nativeSize = UIScreen.main.nativeBounds.size
        generation += 1
        wantsCapture = true
        let picker = SCContentSharingPicker.shared
        // No iPhone o picker já compartilha a tela inteira. `allowedPickerModes`/.singleDisplay só existe
        // no macOS segundo a doc da Apple, e o sample oficial de iOS não configura modo, então não mexemos.
        picker.add(self)
        picker.isActive = true                          // manter ativo enquanto captura (evita parar ao voltar do picker)
        onStateChange?(.picking)
        picker.present()
    }

    @MainActor
    func stop() {
        generation += 1
        wantsCapture = false
        let current = stream
        stream = nil
        Task { try? await current?.stopCapture() }
        SCContentSharingPicker.shared.remove(self)
        SCContentSharingPicker.shared.isActive = false
        onStateChange?(.idle)
    }

    @MainActor
    private func startStream(with filter: SCContentFilter) {
        guard wantsCapture, stream == nil else { return }
        let config = SCStreamConfiguration()
        // Metade da resolução nativa basta para o OCR do cartão e corta CPU/bateria pela metade.
        config.width = Int(nativeSize.width / 2)
        config.height = Int(nativeSize.height / 2)

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        } catch {
            report(.failed("Não consegui ligar a saída de vídeo: \(error.localizedDescription)"))
            return
        }
        self.stream = stream
        let myGeneration = generation
        Task { @MainActor in
            do {
                try await stream.startCapture()
                // stop() (ou stop + start) pode ter acontecido enquanto o startCapture rodava.
                guard self.generation == myGeneration, self.wantsCapture, self.stream === stream else {
                    try? await stream.stopCapture()
                    return
                }
                self.onStateChange?(.running)
            } catch {
                if self.stream === stream { self.stream = nil }
                // Falha de uma geração antiga não interessa: o estado atual é de outro start ou de um stop.
                guard self.generation == myGeneration, self.wantsCapture else { return }
                self.onStateChange?(.failed("A captura não iniciou: \(error.localizedDescription)"))
            }
        }
    }

    @MainActor
    private func streamDidStop(_ stream: SCStream, error: Error) {
        guard self.stream === stream else { return }
        self.stream = nil
        // -3824 = missingBackgroundMode: falta "screen-capture" em UIBackgroundModes.
        onStateChange?(.failed("A captura parou: \(error.localizedDescription)"))
    }

    private func report(_ state: State) {
        Task { @MainActor in self.onStateChange?(state) }
    }
    #else
    // Simulador: o SDK do Simulator não traz ScreenCaptureKit.
    @MainActor func start() { onStateChange?(.failed("Captura de tela só funciona no iPhone real com iOS 27.")) }
    @MainActor func stop() { onStateChange?(.idle) }
    #endif
}

#if canImport(ScreenCaptureKit)
extension ScreenCaptureService: SCContentSharingPickerObserver {
    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        // No iOS não há updateContentFilter: se já havia stream, para e cria outro com o filtro novo.
        Task { @MainActor in
            if let current = self.stream, stream == nil || current === stream {
                self.stream = nil
                try? await current.stopCapture()
            }
            self.startStream(with: filter)
        }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            if self.stream == nil { self.onStateChange?(.idle) }   // cancelar o picker não derruba captura ativa
        }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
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
        guard type == .screen, sampleBuffer.isValid, isCompleteFrame(sampleBuffer),
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let now = CACurrentMediaTime()
        guard now - lastFrameTime >= minFrameGap else { return }
        lastFrameTime = now
        onFrame?(pixelBuffer)
    }

    /// O SCStream manda frames "idle" quando nada mudou na tela. Só os completos têm imagem nova.
    private func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }
}
#endif
