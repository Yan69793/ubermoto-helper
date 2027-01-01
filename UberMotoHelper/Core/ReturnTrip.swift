import Foundation

/// A corrida vista com a volta vazia do destino até a casa do motorista.
///
/// Pedido do Yan em 08/12: corrida para longe (ex.: Freguesia) parece boa no R$/km, mas a volta sozinho
/// não paga nada. Aqui a volta entra como km e tempo sem receber, com o mesmo custo/km da moto.
/// A distância vem da rota de carro da Apple, aproximação da moto.
struct ReturnTrip: Equatable {
    let km: Double
    let minutes: Double?
    let cost: Double
    /// Tarifa ÷ (busca + corrida + volta).
    let revenuePerKm: Double
    /// Lucro da oferta menos o custo da volta.
    let profit: Double
    let grossPerHour: Double?
    let verdict: Verdict

    static func evaluate(_ a: OfferAnalysis, returnKm: Double, returnMinutes: Double?,
                         settings: CostSettings) -> ReturnTrip {
        let km = max(returnKm, 0)
        let cost = km * settings.costPerKm
        let allKm = a.totalKm + km
        let revenuePerKm = allKm > 0 ? a.offer.fare / allKm : 0
        let profit = a.profit - cost
        var grossPerHour: Double?
        var net: Double?
        if let p = a.offer.pickupMin, let t = a.offer.tripMin, let r = returnMinutes, p + t + r > 0 {
            net = profit / ((p + t + r) / 60)
            grossPerHour = a.offer.fare / ((p + t + r) / 60)
        }
        let byNumbers = OfferCalculator.verdict(revenuePerKm: revenuePerKm, grossPerHour: grossPerHour,
                                                profitPerHour: net, profit: profit, settings: settings)
        // O limite que segurou a cor da oferta segura também a cor com a volta.
        return ReturnTrip(km: km, minutes: returnMinutes, cost: cost, revenuePerKm: revenuePerKm, profit: profit,
                          grossPerHour: grossPerHour, verdict: DriverLimits.apply(a.reasons, to: byNumbers))
    }
}
