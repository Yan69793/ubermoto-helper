import Foundation

/// Oferta recebida durante outra corrida.
///
/// Não se sabe se o "X min • Y km" da busca, numa oferta encadeada, já conta o resto da viagem atual. A Uber não
/// documenta e nenhuma leitura prova. Por isso o tempo sai em faixa: no menor, a busca já inclui o que falta da
/// atual; no maior, ela começa depois. A distância da busca entra uma vez só, com o número da plataforma.
struct ChainedRide: Equatable {
    /// A corrida atual pelos números da oferta dela.
    struct Current: Equatable {
        let profit: Double
        /// Busca mais viagem. nil = oferta sem tempo.
        let minutes: Double?
    }

    /// Lucro que a próxima acrescenta: tarifa menos o custo da busca e da viagem dela.
    let addedProfit: Double
    /// Minutos a mais até terminar as duas, contando depois do fim da atual.
    let addedMinutes: ClosedRange<Double>?
    let addedPerHour: ClosedRange<Double>?
    /// As duas somadas, do começo da atual ao fim da próxima.
    let combinedProfit: Double?
    let combinedPerHour: ClosedRange<Double>?
    /// De agora até terminar a próxima.
    let minutesToFinish: ClosedRange<Double>?

    /// `remainingMinutes` = painel do Uber na corrida atual, lido há pouco.
    /// `anotherWaiting` = já há uma corrida guardada entre o painel e esta oferta. O tempo dela não aparece em lugar
    /// nenhum, então a soma das duas e o horário de terminar ficam de fora.
    static func evaluate(next: OfferAnalysis, current: Current?, remainingMinutes: Double?,
                         anotherWaiting: Bool = false) -> ChainedRide {
        let added = next.profit
        var extra: ClosedRange<Double>?
        var finish: ClosedRange<Double>?
        if let pickup = next.offer.pickupMin, let trip = next.offer.tripMin, trip > 0, pickup >= 0,
           let left = remainingMinutes, left >= 0 {
            let range = ((anotherWaiting ? 0 : max(0, pickup - left)) + trip)...(pickup + trip)
            extra = range
            if !anotherWaiting { finish = (left + range.lowerBound)...(left + range.upperBound) }
        }
        let current = anotherWaiting ? nil : current
        var combinedPerHour: ClosedRange<Double>?
        if let current, let minutes = current.minutes, minutes > 0, let extra {
            combinedPerHour = perHour(current.profit + added, (minutes + extra.lowerBound)...(minutes + extra.upperBound))
        }
        return ChainedRide(addedProfit: added, addedMinutes: extra,
                           addedPerHour: extra.map { perHour(added, $0) },
                           combinedProfit: current.map { $0.profit + added },
                           combinedPerHour: combinedPerHour, minutesToFinish: finish)
    }

    /// `minutes` sempre maior que zero aqui.
    private static func perHour(_ profit: Double, _ minutes: ClosedRange<Double>) -> ClosedRange<Double> {
        let a = profit / (minutes.upperBound / 60), b = profit / (minutes.lowerBound / 60)
        return min(a, b)...max(a, b)
    }
}
