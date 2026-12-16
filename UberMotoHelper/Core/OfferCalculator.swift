import Foundation

/// Parâmetros vindos da tela de configurações.
struct CostSettings: Equatable {
    var costPerKm: Double = 0.40          // R$/km da NMAX (combustível + manutenção)
    var minRevenuePerKm: Double = 1.20    // meta mínima de R$/km sobre o km TOTAL (pickup + viagem)
    var minRevenuePerHour: Double = 25.0  // meta mínima de R$/hora bruto
    var minProfitPerHour: Double = 0  // desligado até o motorista definir a meta
    /// Abaixo de meta × tolerância vira vermelho. Entre isso e a meta, amarelo.
    var yellowTolerance: Double = 0.80
    var limits = DriverLimits()
}

enum Verdict: String, Codable {
    case green, yellow, red

    var label: String {
        switch self {
        case .green: "Vale a pena"
        case .yellow: "No limite"
        case .red: "Não compensa"
        }
    }
}

/// Resultado de uma oferta. O número central é `pickupCost`, o custo que a plataforma não mostra.
struct OfferAnalysis: Equatable {
    let offer: ParsedOffer
    let pickupCost: Double          // km_pickup × custo_km
    let totalKm: Double             // pickup + viagem
    let totalCost: Double           // km_total × custo_km
    let revenuePerKm: Double        // tarifa ÷ km_total
    let profit: Double              // tarifa − custo total
    let grossPerHour: Double?       // tarifa ÷ horas totais (nil se o OCR não leu os dois tempos)
    let profitPerHour: Double?
    let paidDistanceShare: Double   // % da distância que é paga
    let verdict: Verdict
    /// Conta da oferta recebida durante outra viagem. Só informa, não muda a cor.
    var chained: ChainedRide? = nil
    /// Limites do motorista que esta oferta tocou. Vazio = nenhum.
    var reasons: [DriverLimits.Reason] = []
}

enum OfferCalculator {

    static func analyze(_ offer: ParsedOffer, settings: CostSettings) -> OfferAnalysis {
        let totalKm = offer.pickupKm + offer.tripKm
        let pickupCost = offer.pickupKm * settings.costPerKm
        let totalCost = totalKm * settings.costPerKm
        let profit = offer.fare - totalCost
        let revenuePerKm = totalKm > 0 ? offer.fare / totalKm : 0

        var grossPerHour: Double?
        var profitPerHour: Double?
        if let p = offer.pickupMin, let t = offer.tripMin, p + t > 0 {
            let hours = (p + t) / 60
            grossPerHour = offer.fare / hours
            profitPerHour = profit / hours
        }

        let reasons = settings.limits.reasons(for: offer)
        let byNumbers = verdict(revenuePerKm: revenuePerKm, grossPerHour: grossPerHour, profitPerHour: profitPerHour,
                                profit: profit, settings: settings)
        return OfferAnalysis(
            offer: offer,
            pickupCost: pickupCost,
            totalKm: totalKm,
            totalCost: totalCost,
            revenuePerKm: revenuePerKm,
            profit: profit,
            grossPerHour: grossPerHour,
            profitPerHour: profitPerHour,
            paidDistanceShare: totalKm > 0 ? offer.tripKm / totalKm : 0,
            verdict: DriverLimits.apply(reasons, to: byNumbers),
            reasons: reasons
        )
    }

    /// Regra de cor:
    /// - vermelho: lucro ≤ 0, ou alguma meta abaixo de meta × tolerância;
    /// - verde: todas as metas disponíveis atingidas;
    /// - amarelo: o resto.
    /// Sem tempo lido, a meta de R$/hora não entra (não se inventa tempo).
    static func verdict(revenuePerKm: Double, grossPerHour: Double?, profitPerHour: Double? = nil, profit: Double, settings: CostSettings) -> Verdict {
        if profit <= 0 { return .red }
        var ratios = [revenuePerKm / max(settings.minRevenuePerKm, 0.01)]
        if let h = grossPerHour { ratios.append(h / max(settings.minRevenuePerHour, 0.01)) }
        if let net = profitPerHour, settings.minProfitPerHour > 0 {
            ratios.append(net / settings.minProfitPerHour)
        }
        if ratios.contains(where: { $0 < settings.yellowTolerance }) { return .red }
        if ratios.allSatisfy({ $0 >= 1 }) { return .green }
        return .yellow
    }
}

extension Double {
    /// "R$ 1,23"
    var brl: String { formatted(.currency(code: "BRL").locale(Locale(identifier: "pt_BR"))) }
    /// "1,2"
    func br(_ digits: Int = 1) -> String {
        formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "pt_BR")))
    }
}
