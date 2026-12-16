import Foundation

/// Deixa passar um quadro a cada `gap` segundos sem perder o último. Antes, o quadro que chegava perto demais do
/// anterior era jogado fora, e se a tela parasse ali o cartão novo só seria lido quando outra coisa mudasse.
struct FrameThrottle<Frame> {
    enum Step: Equatable {
        case forward
        /// Guardado. `wakeAfter` = agende um `wake` (só o primeiro de cada janela pede).
        case hold(wakeAfter: TimeInterval?)
    }

    let gap: TimeInterval
    private var lastForwarded = -TimeInterval.infinity
    private var held: Frame?

    init(gap: TimeInterval) { self.gap = gap }

    mutating func arrive(_ frame: Frame, at now: TimeInterval) -> Step {
        if now - lastForwarded >= gap {
            held = nil
            lastForwarded = now
            return .forward
        }
        let isFirst = held == nil
        held = frame
        return .hold(wakeAfter: isFirst ? gap - (now - lastForwarded) : nil)
    }

    /// nil = não sobrou quadro, ou ele é de uma janela mais nova, que tem o próprio despertar.
    mutating func wake(at now: TimeInterval) -> Frame? {
        guard let frame = held, now - lastForwarded >= gap - 0.005 else { return nil }
        held = nil
        lastForwarded = now
        return frame
    }

    /// Stream encerrado: o quadro guardado era dele.
    mutating func clear() { held = nil }
}
