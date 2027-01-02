import Foundation

/// Marca início e fim do turno por um comando, sem abrir o app (relógio, botão ou automação do app Atalhos).
/// Só mexe no turno em andamento. Odômetro continua sendo preenchido na tela.
enum ShiftMark {
    enum Outcome: Equatable {
        case started(Date), alreadyOpen(since: Date)
        case ended(start: Date, end: Date), nothingOpen
        /// Os turnos gravados não puderam ser lidos. Nada é escrito, para não apagar o que está lá.
        case unreadable

        var text: String {
            func hour(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
            switch self {
            case .started(let d): return "Turno iniciado às \(hour(d))."
            case .alreadyOpen(let d): return "O turno já estava aberto desde \(hour(d))."
            case .ended(let a, let b): return "Turno encerrado, das \(hour(a)) às \(hour(b))."
            case .nothingOpen: return "Não há turno aberto."
            case .unreadable: return "Não foi possível ler os turnos salvos. Nada foi mudado."
            }
        }
    }

    /// `data` nulo = nada a gravar. Os horários ficam em minuto cheio, como na tela: a viagem importada só tem o minuto.
    static func start(_ saved: Data, now: Date, costPerKm: Double) -> (data: Data?, outcome: Outcome) {
        guard var shifts = read(saved) else { return (nil, .unreadable) }
        if let open = shifts.first(where: { $0.end == nil }) { return (nil, .alreadyOpen(since: open.start)) }
        // Encerrar e iniciar no mesmo minuto não pode sobrepor os dois turnos.
        let begin = max(minute(now), shifts.compactMap(\.end).filter { $0 <= now.addingTimeInterval(60) }.max() ?? .distantPast)
        shifts.append(WorkShift(start: begin, costPerKm: costPerKm))
        return write(shifts, .started(begin))
    }

    static func end(_ saved: Data, now: Date) -> (data: Data?, outcome: Outcome) {
        guard var shifts = read(saved) else { return (nil, .unreadable) }
        guard let i = shifts.firstIndex(where: { $0.end == nil }) else { return (nil, .nothingOpen) }
        let end = max(minute(now), shifts[i].start.addingTimeInterval(60))
        shifts[i].end = end
        return write(shifts, .ended(start: shifts[i].start, end: end))
    }

    private static func read(_ saved: Data) -> [WorkShift]? {
        saved.isEmpty ? [] : try? JSONDecoder().decode([WorkShift].self, from: saved)
    }

    private static func write(_ shifts: [WorkShift], _ outcome: Outcome) -> (data: Data?, outcome: Outcome) {
        guard let data = try? JSONEncoder().encode(shifts.sorted { $0.start > $1.start }) else { return (nil, .unreadable) }
        return (data, outcome)
    }

    private static func minute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }
}
