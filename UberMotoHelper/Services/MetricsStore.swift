import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Guarda a telemetria da captura, um JSON por dia em Application Support/diagnostico.
/// Só contagens e tempos (ver CaptureMetrics). Não sai do aparelho sem o motorista exportar.
final class MetricsStore: @unchecked Sendable {

    static let shared = MetricsStore()

    private let lock = NSLock()
    private var current: CaptureMetrics
    private var lastSave = Date.distantPast
    private var dirty = false
    /// O app passa quase o tempo todo em segundo plano (o Uber fica na frente), então grava no caminho,
    /// no máximo a cada `saveInterval`, em vez de esperar o app ir para o fundo.
    private let saveInterval: TimeInterval = 30
    private let directory: URL?

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(directory: URL? = MetricsStore.defaultDirectory()) {
        self.directory = directory
        let today = Self.dayFormatter.string(from: Date())
        current = Self.load(day: today, from: directory) ?? CaptureMetrics(day: today)
    }

    func record(_ event: CaptureEvent, now: Date = Date()) {
        lock.withLock {
            rollIfNeeded(now)
            current.record(event, now: now)
            dirty = true
            // Uma queda pode suspender o processo antes do próximo lote de quadros.
            switch event {
            case .streamDrop, .captureError, .captureBack, .captureBackUnverified, .resumeAttempt, .saveFailure:
                saveLocked(now)
            default:
                if now.timeIntervalSince(lastSave) >= saveInterval { saveLocked(now) }
            }
        }
    }

    /// Dia corrente, para a tela de diagnóstico.
    func today() -> CaptureMetrics {
        lock.withLock {
            rollIfNeeded(Date())
            return current
        }
    }

    func flush() {
        lock.withLock { if dirty { saveLocked(Date()) } }
    }

    /// Todos os dias guardados, do mais antigo para o mais novo, em JSON.
    func exportData() throws -> Data {
        flush()
        let snapshot = today()
        var days: [CaptureMetrics] = []
        if let directory,
           let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "json" {
                if let data = try? Data(contentsOf: file),
                   let day = try? JSONDecoder().decode(CaptureMetrics.self, from: data) {
                    days.append(day)
                }
            }
        }
        days.removeAll { $0.day == snapshot.day }   // o arquivo do dia pode estar até 30 s atrasado
        days.append(snapshot)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(days.sorted { $0.day < $1.day })
    }

    // MARK: - Interno (com `lock`)

    private func rollIfNeeded(_ now: Date) {
        let day = Self.dayFormatter.string(from: now)
        guard day != current.day else { return }
        if dirty { saveLocked(now) }
        current = Self.load(day: day, from: directory) ?? CaptureMetrics(day: day)
    }

    private func saveLocked(_ now: Date) {
        lastSave = now
        guard let directory, let data = try? JSONEncoder().encode(current) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if (try? data.write(to: directory.appendingPathComponent(current.day + ".json"), options: .atomic)) != nil {
            dirty = false
        }
    }

    /// Arquivo do dia que existe mas não decodifica é renomeado para `<dia>.ilegivel-<instante>.txt`,
    /// para o próximo save não apagar a evidência. O dia recomeça do zero.
    private static func load(day: String, from directory: URL?) -> CaptureMetrics? {
        guard let directory else { return nil }
        let file = directory.appendingPathComponent(day + ".json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let metrics = try? JSONDecoder().decode(CaptureMetrics.self, from: data) { return metrics }
        let aside = directory.appendingPathComponent(
            "\(day).ilegivel-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).txt")
        try? FileManager.default.moveItem(at: file, to: aside)
        return nil
    }

    static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("diagnostico", isDirectory: true)
    }
}

/// Arquivo de diagnóstico para o botão de compartilhar. Só gerado quando o motorista toca.
struct MetricsExport: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { _ in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ubermoto-diagnostico.json")
            try MetricsStore.shared.exportData().write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
