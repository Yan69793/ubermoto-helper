import Foundation

/// Uma subida de captura por vez.
///
/// No iOS 27.4 o filtro do seletor vale para um único `startCapture`, e uma escolha só pode chegar duas vezes ao app
/// (registro do `replayd`, 22/12/2026). Sem isto a segunda entrega parava a captura que acabara de subir e tentava de
/// novo com o filtro já gasto: erro -3802, e só fechar o app resolvia.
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
