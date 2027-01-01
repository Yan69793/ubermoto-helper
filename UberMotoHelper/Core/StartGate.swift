import Foundation

/// Uma subida de captura por vez.
///
/// No iOS 27.4 o filtro do seletor vale para um único `startCapture`. No registro de 22/12/2026, depois de uma queda, cada
/// escolha virou dois inícios dentro do app: um subia e era parado por nós, o outro era recusado por filtro já gasto. O
/// diagnóstico do app marcou três -3802 no mesmo dia. Só o processo novo, com um início só, ficou no ar.
/// Por que o app recebe a escolha duas vezes não está provado. Observador repetido no seletor é a hipótese.
/// Fica em Core para ser testável sem ScreenCaptureKit.
struct StartGate {
    private var current: Int?
    private var last = 0

    /// Senha desta subida. nil = já há uma em andamento, a entrega é repetida.
    mutating func begin() -> Int? {
        guard current == nil else { return nil }
        last += 1
        current = last
        return last
    }

    /// Falso depois de `reset()`: outra sessão tomou o lugar enquanto esta esperava.
    func holds(_ ticket: Int) -> Bool { current == ticket }

    /// Subiu ou falhou. Senha antiga não solta a subida de outra.
    mutating func finish(_ ticket: Int) {
        if current == ticket { current = nil }
    }

    /// Iniciar ou Parar: o que estava subindo não segura a próxima escolha.
    mutating func reset() { current = nil }
}
