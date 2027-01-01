import Foundation

/// Limites que o motorista escolhe em Ajustes. 0 ou lista vazia = desligado. O app liga por padrão só a tarifa e o valor
/// por km (ver `SettingsStore.register`). Nada aqui muda a conta: só a cor, e sempre com o motivo escrito.
struct DriverLimits: Equatable {
    var maxPickupKm: Double = 0
    var maxPickupMinutes: Double = 0
    var minFare: Double = 0
    /// R$/km sobre a busca mais a viagem. Corta de vez, ao contrário da meta, que ainda dá amarelo até 80% dela.
    var minPerKm: Double = 0
    var minPassengerRating: Double = 0
    var avoidedBairros: [String] = []
    var preferredBairros: [String] = []

    enum Reason: String, Equatable, CaseIterable {
        case longPickup, lowFare, lowPerKm, lowRating, avoidedDestination, preferredDestination

        /// Sem algarismo: o texto vai no banner, que entra na captura. Casa com OfferParser.ownLineMarkers.
        var label: String {
            switch self {
            case .longPickup: return "Busca acima do seu limite"
            case .lowFare: return "Tarifa abaixo do seu mínimo"
            case .lowPerKm: return "Valor por km abaixo do seu mínimo"
            case .lowRating: return "Passageiro com nota abaixo do seu mínimo"
            case .avoidedDestination: return "Destino na sua lista de evitar"
            case .preferredDestination: return "Destino na sua lista de preferidos"
            }
        }

        /// Melhor cor que a oferta ainda pode ter. Nota e bairro não decidem sozinhos: só tiram o verde.
        var ceiling: Verdict {
            switch self {
            case .longPickup, .lowFare, .lowPerKm: return .red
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
        let km = offer.pickupKm + offer.tripKm
        // Vale o R$/km que a Uber mostra, quando lido: ela divide pelo km exato, e a tela só traz cada perna com uma casa.
        // R$ 10,07 em 1,4 + 5,4 km dá 1,48 na nossa conta e pode ser 1,50 na dela. O parser já recusou o número que não
        // combina com a tarifa e o km. Em centavos: "1,50" na tela não pode ser acusado de menos de 1,50.
        if minPerKm > 0, km > 0, ((offer.platformPerKm ?? offer.fare / km) * 100).rounded() < (minPerKm * 100).rounded() {
            out.append(.lowPerKm)
        }
        if minPassengerRating > 0, let rating = offer.passengerRating, rating < minPassengerRating - 0.001 { out.append(.lowRating) }
        if let bairro = RideTiming.bairro(in: offer.destinationAddress) {
            if avoidedBairros.contains(where: { Self.sameBairro($0, bairro) }) { out.append(.avoidedDestination) }
            else if preferredBairros.contains(where: { Self.sameBairro($0, bairro) }) { out.append(.preferredDestination) }
        }
        return out
    }

    /// Há duas Freguesias, e a Prefeitura as separa com parênteses. Quando um dos lados não diz qual é, vale o nome:
    /// melhor avisar a mais do que um filtro que nunca dispara.
    static func sameBairro(_ a: String, _ b: String) -> Bool {
        let x = ShiftStats.key(a), y = ShiftStats.key(b)
        if x == y { return true }
        guard !x.contains("(") || !y.contains("(") else { return false }
        return baseName(x) == baseName(y)
    }

    private static func baseName(_ key: String) -> String {
        String(key.prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces)
    }

    /// Nome como a Prefeitura escreve. Digitado sem dizer qual das duas, fica só o nome comum. nil = não existe.
    static func officialBairro(_ typed: String) -> String? {
        let wanted = ShiftStats.key(typed)
        guard !wanted.isEmpty else { return nil }
        if let exact = ShiftStats.centers[wanted] { return exact.name }
        guard let shared = ShiftStats.centers.first(where: { $0.key.contains("(") && baseName($0.key) == wanted }) else { return nil }
        return String(shared.value.name.prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces)
    }

    /// Com o mínimo por km acima da meta, a meta não muda mais a cor da oferta: abaixo do mínimo já é vermelho, e dele para
    /// cima ela já foi atingida. Continua valendo na cor "com a volta" para casa, que não tem mínimo próprio.
    /// Os 5% são a folga entre o R$/km que a Uber mostra, usado no mínimo, e a nossa conta, usada na meta.
    static func goalHasNoEffectOnOffer(goal: Double, minPerKm: Double) -> Bool { minPerKm > 0.001 && goal <= minPerKm * 0.95 }

    static func apply(_ reasons: [Reason], to verdict: Verdict) -> Verdict {
        func rank(_ v: Verdict) -> Int { v == .red ? 0 : v == .yellow ? 1 : 2 }
        return reasons.map(\.ceiling).reduce(verdict) { rank($1) < rank($0) ? $1 : $0 }
    }
}
