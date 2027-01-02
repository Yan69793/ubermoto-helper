import Foundation

/// Aprendizado local. Separa o tempo na rua do tempo online em casa e testa uma régua candidata escondida, com as
/// ofertas da rua. Só calcula: nada aqui muda cor, aviso ou ajuste.
///
/// Rua = sessões de viagens (`WorkPace`) mais os turnos marcados. Bloco medido = rua com a leitura viva (`WatchLog`),
/// porque sem leitura a falta de oferta não quer dizer espera.
///
/// A simulação supõe que as ofertas seriam as mesmas com a outra régua. Não prova causa: serve para propor um teste.
enum StreetLearning {
    /// Antes da primeira viagem da sessão já se está na rua. PREMISSA: 15 min. Com turno marcado vale o turno.
    static let lead: TimeInterval = 15 * 60
    /// Turno aberto ou fechado mais longo que isto foi esquecido. Não conta como rua.
    static let maxShift: TimeInterval = 16 * 3600
    /// Parada curta da leitura (abrir o UberMoto, trocar de tela) não separa o bloco.
    static let watchJoin: TimeInterval = 10 * 60

    struct Offer: Equatable, Sendable {
        let date: Date
        let offer: ParsedOffer
    }

    // MARK: - Intervalos

    static func merged(_ list: [DateInterval], gap: TimeInterval = 0) -> [DateInterval] {
        var out: [DateInterval] = []
        for i in list.filter({ $0.duration > 0 }).sorted(by: { $0.start < $1.start }) {
            if let last = out.last, i.start.timeIntervalSince(last.end) <= gap {
                out[out.count - 1] = DateInterval(start: last.start, end: max(last.end, i.end))
            } else { out.append(i) }
        }
        return out
    }

    static func intersection(_ a: [DateInterval], _ b: [DateInterval]) -> [DateInterval] {
        let x = merged(a), y = merged(b)
        return x.flatMap { i in y.compactMap { i.intersection(with: $0) } }.filter { $0.duration > 0 }
    }

    static func hours(_ list: [DateInterval]) -> Double { list.reduce(0) { $0 + $1.duration } / 3600 }

    /// `lead` só entra para achar as ofertas antes da primeira viagem. Nas horas de rua fica 0, como no Ritmo do mês.
    static func street(sessions: [WorkPace.Session], shifts: [WorkShift], now: Date, lead: TimeInterval = 0) -> [DateInterval] {
        let fromTrips = WorkPace.clipped(sessions, at: now).map {
            DateInterval(start: $0.start.addingTimeInterval(-lead), end: min($0.end, max(now, $0.start)))
        }
        let marked = shifts.compactMap { s -> DateInterval? in
            let end = min(s.end ?? now, now)
            guard end > s.start, end.timeIntervalSince(s.start) <= maxShift else { return nil }
            return DateInterval(start: s.start, end: end)
        }
        return merged(fromTrips + marked)
    }

    static func alive(_ watch: [WatchSegment]) -> [DateInterval] {
        merged(watch.filter { $0.end > $0.start }.map { DateInterval(start: $0.start, end: $0.end) }, gap: watchJoin)
    }

    // MARK: - Semana

    struct Week: Equatable {
        var streetHours = 0.0
        /// Parte da rua com a leitura viva.
        var readHours = 0.0
        /// Leitura viva fora da rua, em casa por exemplo.
        var readAwayHours = 0.0
        var gross = 0.0
        var trips = 0
        var grossPerHour: Double? { streetHours > 0 ? gross / streetHours : nil }
        var readShare: Double? { streetHours > 0 ? readHours / streetHours : nil }
    }

    static func week(trips: [TripFigure], street: [DateInterval], watch: [WatchSegment], now: Date, days: Int = 7) -> Week {
        let window = [DateInterval(start: now.addingTimeInterval(-Double(days) * 86_400), end: now)]
        let road = intersection(street, window), read = intersection(alive(watch), window)
        var w = Week()
        w.streetHours = hours(road)
        w.readHours = hours(intersection(road, read))
        w.readAwayHours = max(0, hours(read) - w.readHours)
        let paid = trips.filter { t in t.fare.isFinite && t.fare >= WorkPace.minFare && road.contains { $0.contains(t.date) } }
        w.gross = paid.reduce(0) { $0 + $1.fare }
        w.trips = paid.count
        return w
    }

    // MARK: - Régua escondida

    /// Uma candidata só, escolhida com os dados até 31/12/2026: R$ 20 de lucro por hora e nenhum mínimo por km.
    static let candidateProfitPerHour = 20.0
    /// O menor que os Ajustes deixam escolher. Na prática não decidem: o lucro por hora corta antes.
    static let candidatePerKm = 0.50
    static let candidatePerHour = 5.0
    /// 02/01/2027 às 5h no Rio. Só vale o que vier depois: os dias usados para escolher não servem de prova.
    static let trialStart = Date(timeIntervalSince1970: 1_798_876_800)
    /// Dias de rua em que o resultado é olhado. Olhar todo dia acabaria achando um ganho por sorte.
    static let checkpoints = [10, 20, 30]
    /// Parte dos aceites que vira corrida. Ninguém mediu, então a resposta tem de valer nas três.
    static let confirmations = [0.2, 0.5, 1.0]
    static let minOffersPerDay = 3
    static let rereadWindow: TimeInterval = 180
    private static let runs = 20
    private static let resamples = 400

    static func candidate(from current: CostSettings) -> CostSettings {
        var s = current
        s.minProfitPerHour = candidateProfitPerHour
        s.minRevenuePerKm = candidatePerKm
        s.minRevenuePerHour = candidatePerHour
        s.limits.minPerKm = 0
        return s
    }

    /// Os botões de Ajustes somam passos de 0,05, e a soma não dá o número exato.
    private static func isSame(_ a: CostSettings, _ b: CostSettings) -> Bool {
        [\CostSettings.minProfitPerHour, \.minRevenuePerKm, \.minRevenuePerHour, \.limits.minPerKm].allSatisfy {
            abs(a[keyPath: $0] - b[keyPath: $0]) < 0.001
        }
    }

    struct Comparison: Equatable {
        let confirmation: Double
        let current: Double         // líquido por hora medida
        let candidate: Double
        let low: Double             // intervalo de 90% da diferença
        let high: Double
    }

    enum Verdict: Equatable { case collecting, proposed, discarded, inUse }

    struct Trial: Equatable {
        var verdict: Verdict
        var days: Int               // dias de rua já completos
        var nextCheck: Int?
        var comparisons: [Comparison] = []      // do último ponto de conferência
    }

    private struct Item { let at: Double, net: Double, busy: Double, now: Bool, new: Bool }
    private struct Block { let start: Double, end: Double, items: [Item] }

    static func trial(offers: [Offer], street: [DateInterval], watch: [WatchSegment], current: CostSettings,
                      now: Date, calendar: Calendar) -> Trial {
        let other = candidate(from: current)
        // O dia de hoje ainda está andando: entra quando fechar.
        let window = DateInterval(start: trialStart, end: max(trialStart, WorkPace.dayStart(now, calendar: calendar)))
        let blocks = intersection(intersection(street, alive(watch)), [window])
        let clean = withoutRereads(offers)
        var byDay: [Date: [Block]] = [:]
        for b in blocks {
            let items = clean.filter { b.start <= $0.date && $0.date < b.end }.map { o -> Item in
                let a = OfferCalculator.analyze(o.offer, settings: current)
                return Item(at: o.date.timeIntervalSince1970, net: a.profit,
                            busy: ((o.offer.pickupMin ?? 0) + (o.offer.tripMin ?? 0)) * 60,
                            now: a.verdict == .green,
                            new: OfferCalculator.analyze(o.offer, settings: other).verdict == .green)
            }
            byDay[WorkPace.logicalDay(b.start, calendar: calendar), default: []]
                .append(Block(start: b.start.timeIntervalSince1970, end: b.end.timeIntervalSince1970, items: items))
        }
        let days = byDay.filter { $0.value.reduce(0) { $0 + $1.items.count } >= minOffersPerDay }
            .sorted { $0.key < $1.key }.map(\.value)
        var result = Trial(verdict: .collecting, days: days.count, nextCheck: checkpoints.first { $0 > days.count })
        if isSame(other, current) { result.verdict = .inUse; return result }
        for point in checkpoints where point <= days.count {
            result.comparisons = confirmations.map { compare(Array(days.prefix(point)), confirmation: $0) }
            if result.comparisons.allSatisfy({ $0.low > 0 }) { result.verdict = .proposed; break }
            if result.comparisons.allSatisfy({ $0.high < 0 }) || point == checkpoints.last { result.verdict = .discarded; break }
        }
        if result.verdict != .collecting { result.nextCheck = nil }
        return result
    }

    /// O mesmo cartão relido em até 3 min conta uma vez. Sem tempo ou sem km não dá para simular.
    private static func withoutRereads(_ offers: [Offer]) -> [Offer] {
        var seen: [String: Date] = [:]
        return offers.sorted { $0.date < $1.date }.filter { o in
            let last = seen.updateValue(o.date, forKey: o.offer.signature)
            if let last, o.date.timeIntervalSince(last) < rereadWindow { return false }
            guard let p = o.offer.pickupMin, let t = o.offer.tripMin else { return false }
            return p + t > 0 && o.offer.pickupKm + o.offer.tripKm > 0
        }
    }

    private static func compare(_ days: [[Block]], confirmation p: Double) -> Comparison {
        // (líquido, horas) de cada dia com cada régua. Mesmo sorteio nas duas, para a diferença ser da régua.
        let sums = days.map { blocks -> (now: (Double, Double), new: (Double, Double)) in
            var a = (0.0, 0.0), b = (0.0, 0.0)
            for block in blocks {
                for run in 0..<runs {
                    var dice = Dice(seed: UInt64(block.start) &* 1_000 &+ UInt64(run))
                    let rolls = block.items.map { _ in dice.next() < p }
                    let x = simulate(block, rolls: rolls, accepts: \.now), y = simulate(block, rolls: rolls, accepts: \.new)
                    a.0 += x.net; a.1 += x.hours; b.0 += y.net; b.1 += y.hours
                }
            }
            return (a, b)
        }
        func rate(_ picks: [Int], _ side: (Int) -> (Double, Double)) -> Double {
            let t = picks.map(side).reduce((0.0, 0.0)) { ($0.0 + $1.0, $0.1 + $1.1) }
            return t.1 > 0 ? t.0 / t.1 : 0
        }
        let all = Array(sums.indices)
        var dice = Dice(seed: 7)
        let diffs = (0..<resamples).map { _ -> Double in
            let picks = all.map { _ in min(Int(dice.next() * Double(all.count)), all.count - 1) }
            return rate(picks) { sums[$0].new } - rate(picks) { sums[$0].now }
        }.sorted()
        return Comparison(confirmation: p, current: rate(all) { sums[$0].now }, candidate: rate(all) { sums[$0].new },
                          low: diffs[resamples / 20], high: diffs[resamples - 1 - resamples / 20])
    }

    /// Anda pelas ofertas na ordem. Ocupado, não pega outra. A espera entra nas horas.
    private static func simulate(_ b: Block, rolls: [Bool], accepts: KeyPath<Item, Bool>) -> (net: Double, hours: Double) {
        var free = b.start, net = 0.0
        for (item, confirmed) in zip(b.items, rolls) where item.at >= free && confirmed && item[keyPath: accepts] {
            net += item.net
            free = item.at + item.busy
        }
        return (net, (max(free, b.end) - b.start) / 3600)
    }

    /// Sorteio repetível (SplitMix64): abrir a tela de novo não pode mudar a resposta.
    private struct Dice {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
        }
    }
}
