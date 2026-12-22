import Foundation

/// Um trecho com a captura viva e a leitura ligada, com o nosso app em segundo plano. Só horários, sem lugar.
/// O app não sabe qual aplicativo está na frente: Waze aberto também conta aqui.
struct WatchSegment: Codable, Equatable, Sendable {
    let start: Date
    var end: Date
    /// Por que acabou. nil = ainda aberto, ou, num dia já passado, o app foi encerrado sem aviso.
    var reason: String?
}

/// Trechos de um dia. A espera entre corridas é calculada fora do app, cruzando isto com ofertas e viagens:
/// sem saber quando a leitura estava viva, falta de oferta e falta de leitura parecem a mesma coisa.
struct WatchLog: Codable, Equatable, Sendable {
    enum EndReason: String {
        case onScreen = "app na tela"
        case stopped = "parada"
        case dropped = "queda"
        case droppedByUser = "queda a pedido"
        case silence = "sem quadros"
        case readerStuck = "leitor travado"
        case terminated = "app encerrado"
        case dayChanged = "virada do dia"
    }

    /// Com a tela mudando chega um lote a cada 10 s, com ela parada cerca de um por minuto (iPhone, 22/12).
    /// Mais que isto sem lote é buraco.
    static let maxGap: TimeInterval = 90

    private(set) var segments: [WatchSegment] = []

    var isOpen: Bool { segments.last.map { $0.reason == nil } ?? false }

    /// Chegou um lote de quadros com a leitura ligada. Devolve true quando abre um trecho novo.
    @discardableResult
    mutating func seen(at now: Date) -> Bool {
        if isOpen {
            if alive(at: now) {
                segments[segments.count - 1].end = now
                return false
            }
            segments[segments.count - 1].reason = EndReason.silence.rawValue
        }
        segments.append(WatchSegment(start: now, end: now, reason: nil))
        return true
    }

    /// Fecha o trecho aberto. Sem trecho aberto não faz nada e devolve false.
    @discardableResult
    mutating func close(_ reason: EndReason, at now: Date) -> Bool {
        guard isOpen else { return false }
        let last = segments.count - 1
        if reason == .terminated {
            segments[last].reason = reason.rawValue         // morreu depois do último lote, sem hora conhecida
        } else if alive(at: now) {
            segments[last].end = now
            segments[last].reason = reason.rawValue
        } else {
            segments[last].reason = EndReason.silence.rawValue      // o motivo só chegou depois do buraco
        }
        return true
    }

    /// Relógio que volta para trás também conta como buraco.
    private func alive(at now: Date) -> Bool {
        guard let end = segments.last?.end else { return false }
        return (0...Self.maxGap).contains(now.timeIntervalSince(end))
    }
}
