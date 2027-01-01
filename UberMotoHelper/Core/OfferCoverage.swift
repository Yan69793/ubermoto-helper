import Foundation

/// Quantas viagens do portal tiveram uma oferta parecida lida pelo app. É a única conferência externa da leitura:
/// linha que o OCR não viu não gera erro nenhum.
///
/// Janela e folga medidas na cópia do banco de 16/12/2026 (63 viagens desde a primeira oferta): a oferta vem até
/// 20 min antes em quase todas, e a tarifa final às vezes muda centavos. Sem par não prova oferta perdida.
enum OfferCoverage {
    struct Item: Equatable, Sendable {
        let date: Date
        let fare: Double
    }

    struct Result: Equatable {
        let trips: Int
        let matched: Int
    }

    static let before: TimeInterval = 45 * 60
    static let after: TimeInterval = 5 * 60
    static let fareTolerance = 0.50

    /// Só viagens a partir da primeira oferta guardada. nil = nada a comparar. Cada oferta serve a uma viagem.
    static func evaluate(trips: [Item], offers: [Item]) -> Result? {
        guard let first = offers.map(\.date).min() else { return nil }
        let relevant = trips.filter { $0.date >= first }.sorted { $0.date < $1.date }
        guard !relevant.isEmpty else { return nil }
        var free = offers
        var matched = 0
        for trip in relevant {
            // A tarifa mais próxima, e entre iguais a lida mais perto da viagem.
            var best: (index: Int, fareGap: Double, timeGap: Double)?
            for (index, offer) in free.enumerated() {
                let lead = trip.date.timeIntervalSince(offer.date)
                let fareGap = abs(offer.fare - trip.fare)
                guard lead <= before, lead >= -after, fareGap <= fareTolerance + 0.001 else { continue }
                if let current = best {
                    let better = abs(fareGap - current.fareGap) > 0.001 ? fareGap < current.fareGap : abs(lead) < current.timeGap
                    guard better else { continue }
                }
                best = (index, fareGap, abs(lead))
            }
            guard let best else { continue }
            free.remove(at: best.index)
            matched += 1
        }
        return Result(trips: relevant.count, matched: matched)
    }
}
