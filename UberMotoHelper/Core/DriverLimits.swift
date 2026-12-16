import Foundation

/// Limites que o motorista escolhe em Ajustes. Tudo nasce desligado (0 ou lista vazia) e nada aqui muda a conta:
/// só a cor, e sempre com o motivo escrito.
struct DriverLimits: Equatable {
    var maxPickupKm: Double = 0
    var maxPickupMinutes: Double = 0
    var minFare: Double = 0
    var minPassengerRating: Double = 0
    var avoidedBairros: [String] = []
    var preferredBairros: [String] = []

    enum Reason: String, Equatable, CaseIterable {
        case longPickup, lowFare, lowRating, avoidedDestination, preferredDestination

        /// Sem algarismo: o texto vai no banner, que entra na captura. Casa com OfferParser.ownLineMarkers.
        var label: String {
            switch self {
            case .longPickup: return "Busca acima do seu limite"
            case .lowFare: return "Tarifa abaixo do seu mínimo"
            case .lowRating: return "Passageiro com nota abaixo do seu mínimo"
            case .avoidedDestination: return "Destino na sua lista de evitar"
            case .preferredDestination: return "Destino na sua lista de preferidos"
            }
        }

        /// Melhor cor que a oferta ainda pode ter. Nota e bairro não decidem sozinhos: só tiram o verde.
        var ceiling: Verdict {
            switch self {
            case .longPickup, .lowFare: return .red
            case .lowRating, .avoidedDestination: return .yellow
            case .preferredDestination: return .green
            }
        }
    }

    /// O que não foi lido não conta contra a oferta.
    func reasons(for offer: ParsedOffer) -> [Reason] {
        var out: [Reason] = []
        let tooFar = maxPickupKm > 0 && !offer.pickupUnknown && offer.pickupKm > maxPickupKm + 0.001
        let tooLong = maxPickupMinutes > 0 && (offer.pickupMin ?? 0) > maxPickupMinutes
        if tooFar || tooLong { out.append(.longPickup) }
        if minFare > 0, offer.fare < minFare - 0.001 { out.append(.lowFare) }
        if minPassengerRating > 0, let rating = offer.passengerRating, rating < minPassengerRating - 0.001 { out.append(.lowRating) }
        if let bairro = RideTiming.bairro(in: offer.destinationAddress).map(ShiftStats.key) {
            if avoidedBairros.contains(where: { ShiftStats.key($0) == bairro }) { out.append(.avoidedDestination) }
            else if preferredBairros.contains(where: { ShiftStats.key($0) == bairro }) { out.append(.preferredDestination) }
        }
        return out
    }

    static func apply(_ reasons: [Reason], to verdict: Verdict) -> Verdict {
        func rank(_ v: Verdict) -> Int { v == .red ? 0 : v == .yellow ? 1 : 2 }
        return reasons.map(\.ceiling).reduce(verdict) { rank($1) < rank($0) ? $1 : $0 }
    }
}
