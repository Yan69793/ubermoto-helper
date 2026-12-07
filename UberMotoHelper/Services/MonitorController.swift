import Foundation
import Observation
import SwiftData

/// Liga captura -> processador -> cálculo -> notificação -> histórico. É o único estado que as views observam.
@MainActor
@Observable
final class MonitorController {

    private(set) var state: ScreenCaptureService.State = .idle
    private(set) var lastAnalysis: OfferAnalysis?
    private(set) var lastAnalysisDate: Date?
    private(set) var offersSeen = 0
    private(set) var lastOCRText = ""          // para depurar o parser na tela

    var isRunning: Bool { state == .running || state == .picking }

    private let capture = ScreenCaptureService()
    private let processor = FrameProcessor()
    private var modelContext: ModelContext?

    init() {
        capture.onFrame = { [processor] buffer in processor.ingest(buffer) }
        capture.onStateChange = { [weak self] newState in self?.state = newState }
        processor.onOffer = { [weak self] output in
            Task { @MainActor in self?.handle(output) }
        }
        processor.onDebugText = { [weak self] text in
            Task { @MainActor in self?.lastOCRText = text }
        }
    }

    func attach(_ context: ModelContext) {
        modelContext = context
        purgeOldAddresses()
    }

    /// Retenção do endereço do passageiro (Ajustes). Roda ao abrir o app e sempre que ele volta para a tela.
    func purgeOldAddresses() {
        guard let modelContext else { return }
        OfferRecord.purgeAddresses(olderThan: SettingsStore.addressRetentionHours, in: modelContext)
    }

    func toggle() {
        if isRunning { stop() } else { Task { await start() } }
    }

    func start() async {
        _ = await NotificationService.shared.requestAuthorization()
        processor.reset()
        capture.start()
    }

    func stop() { capture.stop() }

    /// `visible` = o app pode estar na tela (scenePhase diferente de .background). Nesse caso o OCR pausa,
    /// porque a tela do app tem R$ e km. A captura continua viva e a leitura volta quando o Uber vem para a frente.
    func appBecameActive(_ visible: Bool) {
        processor.setPaused(visible)
        if visible { purgeOldAddresses() }
    }

    /// Entrada única para uma oferta lida, venha da captura ou do teste manual.
    /// `simulated` = teste manual: mostra o cartão e notifica, mas não grava no histórico real.
    func handle(_ output: FrameProcessor.Output, simulated: Bool = false) {
        let settings = SettingsStore.current()
        let analysis = OfferCalculator.analyze(output.offer, settings: settings)
        lastAnalysis = analysis
        lastAnalysisDate = .now
        if !simulated { offersSeen += 1 }

        if !(SettingsStore.notifyOnlyGreenYellow && analysis.verdict == .red) {
            NotificationService.shared.notify(analysis, sound: SettingsStore.soundEnabled)
        }
        if !simulated, let modelContext {
            modelContext.insert(OfferRecord(analysis: analysis, costPerKm: settings.costPerKm, rawText: output.rawText))
            try? modelContext.save()
        }
    }

    /// Simula uma oferta a partir de texto colado. Serve para validar parser e cálculo sem sair de casa.
    func analyzeManual(text: String) -> Bool {
        let lines = text.components(separatedBy: .newlines)
        guard let offer = OfferParser.parse(lines: lines) else { return false }
        handle(.init(offer: offer, rawText: text), simulated: true)
        return true
    }
}
