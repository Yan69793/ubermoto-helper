import Foundation

/// Uma corrida medida pela tela do Uber. Sem endereço e sem nome, só o bairro.
struct RideTiming: Codable, Equatable {
    /// Início da viagem ("Destino de" na tela).
    let startedAt: Date
    /// Da leitura da oferta até o início da viagem. Inclui deslocamento e espera.
    let waitMinutes: Double?
    let tripMinutes: Double
    /// Informado pela plataforma na oferta.
    let offeredPickupMinutes: Double?
    let offeredTripMinutes: Double
    var origin: String?
    var destination: String?

    static let key = "rideTimings.v1"

    /// nil = falta evidência. A viagem precisa ter sido vista do começo até perto do fim.
    static func measure(detail: DestinationQueue.Detail, endedAt: Date?, remainingAtEnd: Double?,
                        offeredPickup: Double?, offeredTrip: Double?, origin: String?, destination: String?) -> RideTiming? {
        guard let start = detail.tripStartedAt, detail.tripStartSeen, detail.pickupSeenAt != nil, let endedAt, let offeredTrip, offeredTrip > 0,
              let remainingAtEnd, remainingAtEnd <= 2 else { return nil }
        let trip = endedAt.timeIntervalSince(start) / 60
        guard trip > 0, trip <= 180 else { return nil }
        let wait = detail.readAt.map { start.timeIntervalSince($0) / 60 }.flatMap { (0...180).contains($0) ? $0 : nil }
        return RideTiming(startedAt: start, waitMinutes: wait, tripMinutes: trip, offeredPickupMinutes: offeredPickup,
                          offeredTripMinutes: offeredTrip, origin: origin, destination: destination)
    }

    struct Factor: Equatable { let ratio: Double; let count: Int }

    /// Mediana de medido sobre informado, a até 2 h do horário atual, nos últimos 60 dias. Menos de 5 = sem resposta.
    static func factor(_ samples: [RideTiming], at now: Date, calendar: Calendar = .current) -> Factor? {
        let hour = calendar.component(.hour, from: now)
        let ratios = samples.filter {
            let age = now.timeIntervalSince($0.startedAt)
            let gap = abs(calendar.component(.hour, from: $0.startedAt) - hour)
            return age >= 0 && age <= 60 * 86_400 && min(gap, 24 - gap) <= 2 && $0.offeredTripMinutes > 0
        }.map { $0.tripMinutes / $0.offeredTripMinutes }.sorted()
        guard ratios.count >= 5 else { return nil }
        let mid = ratios.count / 2
        return Factor(ratio: (ratios[(ratios.count - 1) / 2] + ratios[mid]) / 2, count: ratios.count)
    }

    static func load(_ defaults: UserDefaults = .standard) -> [RideTiming] {
        (try? JSONDecoder().decode([RideTiming].self, from: defaults.data(forKey: key) ?? Data())) ?? []
    }

    static func append(_ sample: RideTiming, defaults: UserDefaults = .standard) {
        // Arquivo ilegível não é sobrescrito: melhor perder uma medida do que todas.
        let raw = defaults.data(forKey: key) ?? Data()
        guard raw.isEmpty || (try? JSONDecoder().decode([RideTiming].self, from: raw)) != nil else { return }
        if let data = try? JSONEncoder().encode(Array((load(defaults) + [sample]).suffix(400))) { defaults.set(data, forKey: key) }
    }

    /// "R. Exemplo, 1, Bairro, Rio de Janeiro" -> "Bairro". nil na dúvida.
    /// O OCR às vezes gruda a UF, o CEP ou um texto da tela depois da cidade, repete a cidade ou corta a rua.
    /// Endereço sem a cidade continua nil: Centro, por exemplo, existe também nos municípios vizinhos.
    static func bairro(in address: String?) -> String? {
        guard let address else { return nil }
        let parts = address.replacingOccurrences(of: " - ", with: ",").components(separatedBy: CharacterSet(charactersIn: ",–"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func isCity(_ part: String) -> Bool { ShiftStats.key(part).hasPrefix("rio de janeiro") }
        guard let city = parts.lastIndex(where: isCity), let index = parts[..<city].lastIndex(where: { !isCity($0) }) else { return nil }
        let last = parts[index]
        if DriverLimits.officialBairro(last) != nil { return last }
        guard index >= 1, (3...40).contains(last.count), !last.contains(where: \.isNumber) else { return nil }
        return last
    }
}
