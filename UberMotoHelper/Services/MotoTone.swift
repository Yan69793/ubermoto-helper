import Foundation
import UserNotifications

/// Tom curto de notificação local. Não inicia uma sessão de áudio nem altera o volume.
enum MotoTone: String, CaseIterable {
    case up, steady, down, incomplete
    /// Não são cor de oferta: alerta de área mapeada e captura parada. Têm três notas, para não soar como VALE.
    case area, stopped

    static func select(_ analysis: OfferAnalysis) -> Self {
        guard analysis.profitPerHour != nil else { return .incomplete }
        switch analysis.verdict {
        case .green: return .up
        case .yellow: return .steady
        case .red: return .down
        }
    }

    private var name: String { "moto-v1-\(rawValue).wav" }
    private var file: URL { URL.libraryDirectory.appending(path: "Sounds").appending(path: name) }

    var notification: UNNotificationSound {
        guard FileManager.default.fileExists(atPath: file.path) else { return .default }
        return UNNotificationSound(named: UNNotificationSoundName(rawValue: name))
    }

    static func prepare() {
        for tone in allCases where !FileManager.default.fileExists(atPath: tone.file.path) {
            do {
                try FileManager.default.createDirectory(at: tone.file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try tone.wav().write(to: tone.file, options: .atomic)
            } catch { continue } // Sem arquivo, o aviso usa o som padrão.
        }
    }

    func wav() -> Data {
        let notes: [Double]
        switch self {
        case .up: notes = [550, 825]
        case .steady: notes = [550, 550]
        case .down: notes = [825, 550]
        case .incomplete: notes = [440]
        case .area: notes = [700, 500, 700]
        case .stopped: notes = [440, 440, 440]
        }
        let rate = 16000
        let length = 3200
        let size = length * 2 * notes.count
        var bytes = Data()
        func tag(_ text: String) { bytes.append(contentsOf: text.utf8) }
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        tag("RIFF"); put(UInt32(36 + size)); tag("WAVEfmt "); put(UInt32(16))
        put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2))
        put(UInt16(2)); put(UInt16(16)); tag("data"); put(UInt32(size))
        for hz in notes {
            for i in 0..<length {
                let amplitude = max(0, min(1, Double(min(i, 2400 - i)) / 160))
                let phase = 2 * Double.pi * hz * Double(i) / Double(rate)
                put(Int16(10000 * amplitude * sin(phase)))
            }
        }
        return bytes
    }
}
