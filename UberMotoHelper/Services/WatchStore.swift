import Foundation

/// Guarda os trechos de leitura viva (`WatchLog`), um JSON por dia em Application Support/vigia.
/// Fica no iPhone. Só sai na cópia do histórico, que o motorista gera por toque.
final class WatchStore: @unchecked Sendable {

    static let shared = WatchStore()
    static let retentionDays = 180

    private let lock = NSLock()
    private let directory: URL?
    private var day: String
    private var log: WatchLog
    private var lastSave = Date.distantPast
    private let saveInterval: TimeInterval = 30

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    init(directory: URL? = WatchStore.defaultDirectory(), now: Date = Date()) {
        self.directory = directory
        day = Self.dayFormatter.string(from: now)
        log = Self.load(day: day, from: directory)
        // Processo novo com trecho aberto: o anterior morreu sem fechar.
        if log.close(.terminated, at: now) { saveLocked(now) }
        prune(now)
    }

    func seen(at now: Date) {
        lock.withLock {
            rollIfNeeded(now)
            if log.seen(at: now) || now.timeIntervalSince(lastSave) >= saveInterval { saveLocked(now) }
        }
    }

    func close(_ reason: WatchLog.EndReason, at now: Date = Date()) {
        lock.withLock {
            if log.close(reason, at: now) { saveLocked(now) }
        }
    }

    /// Todos os trechos guardados, em ordem.
    func all() -> [WatchSegment] {
        lock.withLock {
            var out = log.segments
            for file in files() where file.deletingPathExtension().lastPathComponent != day {
                if let data = try? Data(contentsOf: file), let old = try? JSONDecoder().decode(WatchLog.self, from: data) {
                    out += old.segments
                }
            }
            return out.sorted { $0.start < $1.start }
        }
    }

    // MARK: - Interno

    private func files() -> [URL] {
        guard let directory,
              let found = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        return found.filter { $0.pathExtension == "json" }
    }

    private func rollIfNeeded(_ now: Date) {
        let today = Self.dayFormatter.string(from: now)
        guard today != day else { return }
        if log.close(.dayChanged, at: now) { saveLocked(now) }
        day = today
        log = Self.load(day: today, from: directory)
    }

    private func saveLocked(_ now: Date) {
        lastSave = now
        guard let directory, let data = try? JSONEncoder().encode(log) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent(day + ".json"), options: .atomic)
    }

    /// Só apaga arquivo com nome de dia e mais velho que o prazo.
    private func prune(_ now: Date) {
        let cutoff = now.addingTimeInterval(-Double(Self.retentionDays) * 86_400)
        for file in files() {
            guard let date = Self.dayFormatter.date(from: file.deletingPathExtension().lastPathComponent),
                  date < cutoff else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Arquivo ilegível é renomeado, para o próximo save não apagar a evidência (mesma regra do `MetricsStore`).
    private static func load(day: String, from directory: URL?) -> WatchLog {
        guard let file = directory?.appendingPathComponent(day + ".json"),
              let data = try? Data(contentsOf: file) else { return WatchLog() }
        if let log = try? JSONDecoder().decode(WatchLog.self, from: data) { return log }
        let aside = file.deletingLastPathComponent().appendingPathComponent("\(day).ilegivel-\(UUID().uuidString.prefix(8)).txt")
        try? FileManager.default.moveItem(at: file, to: aside)
        return WatchLog()
    }

    static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("vigia", isDirectory: true)
    }
}
