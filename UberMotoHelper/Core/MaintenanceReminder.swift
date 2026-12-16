import Foundation

/// Próxima revisão contra o odômetro dos turnos. Só fala quando está perto ou vencida.
enum MaintenanceReminder {
    /// Premissa, a confirmar com o Yan: perto do que ele roda em dois ou três turnos.
    static let warningKm = 300.0

    /// Maior leitura de odômetro anotada em qualquer turno.
    static func odometer(_ shifts: [WorkShift]) -> Double? {
        shifts.flatMap { [$0.initialKm, $0.finalKm] }.compactMap { $0 }.filter { $0 > 0 }.max()
    }

    /// nil = sem dado, ou ainda longe.
    static func message(next: Double, odometer: Double?) -> String? {
        guard next > 0, let odometer else { return nil }
        let left = next - odometer
        if left <= 0 { return "Revisão da NMAX vencida há \((-left).br(0)) km." }
        return left <= warningKm ? "Faltam \(left.br(0)) km para a revisão da NMAX." : nil
    }
}
