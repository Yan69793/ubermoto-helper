import Foundation

/// Consenso temporal em SOMBRA (pesquisa de 10/12/2026, ideia 1).
///
/// Mede, sem mudar nenhum alerta, se uma oferta ganharia uma segunda leitura igual e em quanto tempo.
/// Só com esse número dá para decidir se "esperar duas leituras em três" cabe no tempo do cartão.
/// A assinatura é a de `ParsedOffer.signature` (tarifa + km total), que não carrega endereço.
struct OfferConsensus {

    enum Outcome: Equatable, Sendable {
        /// Assinatura nova, sem outra leitura pendente na janela.
        case first
        /// Assinatura nova enquanto outra, diferente, ainda esperava confirmação. Uma das duas pode ser
        /// leitura errada. Também acontece com duas ofertas reais seguidas, e o número não distingue os casos.
        case conflict
        /// Segunda leitura igual. Sai uma única vez por oferta, com o tempo desde a primeira.
        case confirmed(delay: TimeInterval)
        /// Leitura a mais de uma oferta já confirmada.
        case repeated
    }

    /// Quantas leituras recentes ficam na janela ("2 de 3").
    var capacity = 3
    /// Leitura mais velha que isso sai da janela.
    var validity: TimeInterval = 12
    /// Por quanto tempo uma oferta confirmada é lembrada (igual à deduplicação do FrameProcessor).
    var memory: TimeInterval = 60

    private var readings: [(signature: String, at: Date)] = []
    private var confirmed: [String: Date] = [:]

    init(capacity: Int = 3, validity: TimeInterval = 12, memory: TimeInterval = 60) {
        self.capacity = capacity
        self.validity = validity
        self.memory = memory
    }

    mutating func observe(signature: String, at now: Date) -> Outcome {
        readings.removeAll { now.timeIntervalSince($0.at) > validity }
        confirmed = confirmed.filter { now.timeIntervalSince($0.value) <= memory }

        if confirmed[signature] != nil {
            confirmed[signature] = now          // enquanto o cartão fica na tela, a oferta segue lembrada
            return .repeated
        }
        if let earlier = readings.first(where: { $0.signature == signature }) {
            confirmed[signature] = now
            readings.removeAll { $0.signature == signature }
            return .confirmed(delay: now.timeIntervalSince(earlier.at))
        }
        let pendingOther = !readings.isEmpty    // tudo o que resta na janela é leitura ainda não confirmada
        readings.append((signature, now))
        if readings.count > capacity { readings.removeFirst(readings.count - capacity) }
        return pendingOther ? .conflict : .first
    }
}
