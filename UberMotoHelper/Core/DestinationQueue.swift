import Foundation

/// Corrida atual e próxima, independentes das ofertas que chegam depois.
///
/// Cenário que manda aqui: em viagem na A, o motorista aceita B e depois aparece C. B continua guardada até ele
/// trocar, encerrar ou o prazo vencer. Uma oferta nova nunca ocupa espaço sozinha.
///
/// Só IDs e horários ficam nas preferências. O endereço lido continua no histórico local, com a limpeza de lá.
/// Exceção: o destino que o motorista corrigiu à mão, apagado junto com a corrida.
struct DestinationQueue: Codable, Equatable {
    static let key = "pinnedTripIDs"
    static let maxHours = 3.0
    /// Leitura do painel mais velha que isto não diz mais em que etapa a corrida está.
    static let stageFreshness: TimeInterval = 1_800

    typealias Stage = NavigationReading.Stage

    enum Source: String, Codable { case driver, screen }
    enum Ending: String, Codable { case finished, cancelled, replaced }

    struct Detail: Codable, Equatable {
        var source: Source = .driver
        /// Quando a oferta foi lida.
        var readAt: Date?
        /// Só quando a tela mostrou o aceite. Fixar à mão não diz a que horas a corrida foi aceita.
        var acceptedAt: Date?
        /// Fixada como atual com OUTRA viagem em andamento: o "Destino de" da tela ainda não é desta.
        var waitsForPickup = false
        var pickupSeenAt: Date?
        var tripStartedAt: Date?
        /// O painel do embarque tinha sido visto logo antes: o começo da viagem é real, e não a volta da captura.
        var tripStartSeen = false
        /// O motorista disse que a viagem na tela é desta corrida. Vale como o embarque que o app não viu.
        var tripConfirmed = false
        /// Um "Destino de" passou enquanto ela esperava o embarque: ou era de outra corrida, ou o embarque foi perdido.
        var tripWhileWaiting = false
        var correctedDestination: String?

        mutating func forgetTrip() {
            pickupSeenAt = nil
            tripStartedAt = nil
            tripStartSeen = false
            tripConfirmed = false
            tripWhileWaiting = false
        }

        init() {}

        private enum CodingKeys: String, CodingKey {
            case source, readAt, acceptedAt, waitsForPickup, pickupSeenAt, tripStartedAt, tripStartSeen
            case tripConfirmed, tripWhileWaiting, correctedDestination
        }

        /// Campo novo ausente não pode apagar o destino que o motorista corrigiu.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .driver
            readAt = try c.decodeIfPresent(Date.self, forKey: .readAt)
            acceptedAt = try c.decodeIfPresent(Date.self, forKey: .acceptedAt)
            waitsForPickup = try c.decodeIfPresent(Bool.self, forKey: .waitsForPickup) ?? false
            pickupSeenAt = try c.decodeIfPresent(Date.self, forKey: .pickupSeenAt)
            tripStartedAt = try c.decodeIfPresent(Date.self, forKey: .tripStartedAt)
            tripStartSeen = try c.decodeIfPresent(Bool.self, forKey: .tripStartSeen) ?? false
            tripConfirmed = try c.decodeIfPresent(Bool.self, forKey: .tripConfirmed) ?? false
            tripWhileWaiting = try c.decodeIfPresent(Bool.self, forKey: .tripWhileWaiting) ?? false
            correctedDestination = try c.decodeIfPresent(String.self, forKey: .correctedDestination)
        }
    }

    struct Slots: Codable, Equatable {
        var current: UUID?
        var next: UUID?
        var previous: UUID?
        var ending: Ending?
        /// Saiu porque o motorista fixou outra no lugar. Separada da anterior: o fim da atual não pode apagá-la.
        var replaced: UUID?

        var all: [UUID] { [current, next, previous, replaced].compactMap { $0 } }
    }

    /// Possível aceite, sem confirmação. Nunca ocupa espaço sozinho.
    struct Suggestion: Codable, Equatable {
        let id: UUID
        let at: Date
        /// true = a tela mostrou o aceite, mas os dois espaços estavam ocupados ou a leitura deixou dúvida.
        let seenOnScreen: Bool
    }

    private(set) var slots = Slots()
    private(set) var undoSlots: Slots?
    /// O último passo foi do app, pela tela, e não do motorista.
    private(set) var undoWasAutomatic = false
    private(set) var details: [String: Detail] = [:]
    private(set) var suggestion: Suggestion?
    /// Última etapa confirmada no painel do Uber, quando começou e quando foi vista pela última vez.
    private(set) var stage: Stage?
    private(set) var stageSince: Date?
    private(set) var stageAt: Date?
    /// Último tempo restante lido nessa etapa, para saber se a viagem chegou mesmo ao fim.
    private(set) var stageMinutes: Double?
    /// Muito tempo sem ver o Uber com duas corridas guardadas: o app não sabe mais qual é a atual.
    private(set) var needsCheck = false
    /// Última mudança da fila, e última vez que o motorista encerrou ou trocou a atual à mão.
    private(set) var changedAt: Date?
    private(set) var closedAt: Date?

    var current: UUID? { slots.current }
    var next: UUID? { slots.next }
    var previous: UUID? { slots.previous }
    var canUndo: Bool { undoSlots != nil }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case current, next, previous, ending, undoSlots, undoWasAutomatic, details, suggestion, stage, stageSince, stageAt, stageMinutes
        case replaced, needsCheck, changedAt, closedAt
    }

    /// O formato antigo só tinha `current` e `next`. Campo novo ausente ou ilegível não pode derrubar o que estava fixado.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slots.current = try c.decodeIfPresent(UUID.self, forKey: .current)
        slots.next = try c.decodeIfPresent(UUID.self, forKey: .next)
        slots.previous = (try? c.decodeIfPresent(UUID.self, forKey: .previous)) ?? nil
        slots.ending = (try? c.decodeIfPresent(Ending.self, forKey: .ending)) ?? nil
        slots.replaced = (try? c.decodeIfPresent(UUID.self, forKey: .replaced)) ?? nil
        needsCheck = ((try? c.decodeIfPresent(Bool.self, forKey: .needsCheck)) ?? nil) ?? false
        changedAt = (try? c.decodeIfPresent(Date.self, forKey: .changedAt)) ?? nil
        closedAt = (try? c.decodeIfPresent(Date.self, forKey: .closedAt)) ?? nil
        undoSlots = (try? c.decodeIfPresent(Slots.self, forKey: .undoSlots)) ?? nil
        undoWasAutomatic = ((try? c.decodeIfPresent(Bool.self, forKey: .undoWasAutomatic)) ?? nil) ?? false
        details = ((try? c.decodeIfPresent([String: Detail].self, forKey: .details)) ?? nil) ?? [:]
        suggestion = (try? c.decodeIfPresent(Suggestion.self, forKey: .suggestion)) ?? nil
        stage = (try? c.decodeIfPresent(Stage.self, forKey: .stage)) ?? nil
        stageSince = (try? c.decodeIfPresent(Date.self, forKey: .stageSince)) ?? nil
        stageAt = (try? c.decodeIfPresent(Date.self, forKey: .stageAt)) ?? nil
        stageMinutes = (try? c.decodeIfPresent(Double.self, forKey: .stageMinutes)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(slots.current, forKey: .current)
        try c.encodeIfPresent(slots.next, forKey: .next)
        try c.encodeIfPresent(slots.previous, forKey: .previous)
        try c.encodeIfPresent(slots.ending, forKey: .ending)
        try c.encodeIfPresent(slots.replaced, forKey: .replaced)
        try c.encode(needsCheck, forKey: .needsCheck)
        try c.encodeIfPresent(changedAt, forKey: .changedAt)
        try c.encodeIfPresent(closedAt, forKey: .closedAt)
        try c.encodeIfPresent(undoSlots, forKey: .undoSlots)
        try c.encode(undoWasAutomatic, forKey: .undoWasAutomatic)
        try c.encode(details, forKey: .details)
        try c.encodeIfPresent(suggestion, forKey: .suggestion)
        try c.encodeIfPresent(stage, forKey: .stage)
        try c.encodeIfPresent(stageSince, forKey: .stageSince)
        try c.encodeIfPresent(stageAt, forKey: .stageAt)
        try c.encodeIfPresent(stageMinutes, forKey: .stageMinutes)
    }

    // MARK: Leitura e gravação

    static func load(_ defaults: UserDefaults = .standard) -> DestinationQueue {
        (try? JSONDecoder().decode(Self.self, from: defaults.data(forKey: key) ?? Data())) ?? Self()
    }

    /// Único caminho de escrita: lê o que está gravado, muda e grava. Notificação, tela e captura passam por aqui.
    @discardableResult
    static func update<T>(_ defaults: UserDefaults = .standard, _ change: (inout DestinationQueue) -> T) -> T {
        let before = load(defaults)
        var queue = before
        let result = change(&queue)
        if queue != before, let data = try? JSONEncoder().encode(queue) { defaults.set(data, forKey: key) }
        return result
    }

    static func pin(_ id: UUID, next: Bool, readAt: Date? = nil, defaults: UserDefaults = .standard) {
        update(defaults) { $0.assign(id, asNext: next, readAt: readAt) }
    }

    static func lifetime(hours: Double) -> TimeInterval {
        (hours > 0 ? min(maxHours, hours) : maxHours) * 3_600
    }

    func detail(_ id: UUID?) -> Detail? { id.flatMap { details[$0.uuidString] } }

    // MARK: Ações do motorista

    mutating func assign(_ id: UUID, asNext: Bool, readAt: Date? = nil, source: Source = .driver, now: Date = .now) {
        let staysCurrent = slots.current == id && !asNext
        remember(automatic: source == .screen, at: now)
        if slots.previous == id { slots.previous = nil; slots.ending = nil }
        if slots.replaced == id { slots.replaced = nil }
        if asNext {
            if slots.current == id { slots.current = nil }
            if let old = slots.next, old != id { retire(old, .replaced) }
            slots.next = id
        } else {
            if slots.next == id { slots.next = nil }
            if let old = slots.current, old != id { retire(old, .replaced) }
            slots.current = id
        }
        var detail = details[id.uuidString] ?? Detail()
        detail.source = source
        detail.readAt = readAt ?? detail.readAt
        // Voltou para a fila ou mudou de espaço: a viagem já vista não é mais evidência do que vem agora.
        if !staysCurrent { detail.forgetTrip() }
        // Aceita agora pela tela: o embarque dela ainda vem. Fixada à mão: só quando a viagem que está na tela
        // começou antes de esta oferta existir, porque aí é de outra corrida.
        detail.waitsForPickup = source == .screen
            || (!asNext && inTrip(now) && (detail.readAt.map { read in stageSince.map { $0 < read } ?? false } ?? false))
        details[id.uuidString] = detail
        if suggestion?.id == id { suggestion = nil }
        dropUnusedDetails()
    }

    /// "Tornar atual": a próxima assume e a atual fica consultável como anterior.
    /// `confirmed` = o motorista respondeu que a próxima já é a corrida da tela.
    mutating func advance(ending: Ending = .finished, automatic: Bool = false, confirmed: Bool = false, now: Date = .now) {
        remember(automatic: automatic, at: now)
        if !automatic { closedAt = now }
        if let old = slots.current { retire(old, ending) }
        slots.current = slots.next
        slots.next = nil
        // Trocou à mão com a viagem anterior ainda na tela: aquele "Destino de" não é desta corrida.
        // "Já é a próxima" é o contrário, mas a última leitura ainda pode ser da anterior: a viagem desta só começa
        // com um "Destino de" lido depois do toque. Sem ele, o próximo "Encontro com" é o embarque dela.
        if let id = slots.current {
            var detail = details[id.uuidString] ?? Detail()
            detail.waitsForPickup = !automatic && !confirmed && (inTrip(now) || detail.source == .screen)
            if confirmed, inTrip(now) { detail.tripConfirmed = true }
            details[id.uuidString] = detail
        }
        dropUnusedDetails()
    }

    /// Encerrada ou cancelada pelo motorista. A próxima assume, se houver.
    mutating func close(_ ending: Ending, now: Date = .now) { advance(ending: ending, now: now) }

    /// "Já é a próxima", em resposta a `needsCheck`.
    mutating func confirmNext(now: Date = .now) {
        guard needsCheck, slots.next != nil else { return }
        advance(confirmed: true, now: now)
    }

    /// "A atual está certa", depois de muito tempo sem ver o Uber.
    mutating func confirmCurrent(now: Date = .now) {
        guard needsCheck else { return }
        needsCheck = false
        changedAt = now
        guard let id = slots.current else { return }
        var detail = details[id.uuidString] ?? Detail()
        detail.waitsForPickup = false
        detail.tripWhileWaiting = false
        if stage == .toPickup {
            detail.forgetTrip()
            detail.pickupSeenAt = now
        } else {
            if detail.tripStartedAt == nil { detail.tripStartedAt = now }
            detail.tripConfirmed = true
        }
        details[id.uuidString] = detail
    }

    mutating func removeNext(now: Date = .now) {
        remember(at: now)
        slots.next = nil
        dropUnusedDetails()
    }

    mutating func removeCurrent(now: Date = .now) {
        remember(at: now)
        slots.current = nil
        dropUnusedDetails()
    }

    mutating func undo(now: Date = .now) {
        guard let undoSlots else { return }
        let rideMoved = slots.current != undoSlots.current
        slots = undoSlots
        self.undoSlots = nil
        needsCheck = false
        changedAt = now
        closedAt = nil
        for id in slots.all where details[id.uuidString] == nil {
            details[id.uuidString] = Detail()
        }
        // A evidência que fez a fila andar já foi usada. Sem isto a próxima leitura desfaria o desfazer.
        if undoWasAutomatic, rideMoved, let current = slots.current {
            details[current.uuidString]?.forgetTrip()
            details[current.uuidString]?.waitsForPickup = true
        }
        dropUnusedDetails()
    }

    /// Passageiro mudou o destino. Vazio volta para o que foi lido.
    mutating func correctDestination(_ text: String, for id: UUID) {
        guard [slots.current, slots.next].contains(id) else { return }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        details[id.uuidString, default: Detail()].correctedDestination = clean.isEmpty ? nil : clean
    }

    mutating func dismissSuggestion() { suggestion = nil }

    /// Tira o que passou do prazo, contado da leitura da oferta.
    mutating func prune(lifetime: TimeInterval, now: Date = .now) {
        // Fixada pelo formato antigo, sem data: o prazo conta a partir de agora, senão nunca venceria.
        for id in slots.all where detail(id)?.readAt == nil {
            details[id.uuidString, default: Detail()].readAt = now
        }
        func old(_ id: UUID?) -> Bool {
            guard let read = detail(id)?.readAt else { return false }
            return now.timeIntervalSince(read) >= lifetime
        }
        if old(slots.current) { slots.current = nil }
        if old(slots.next) { slots.next = nil }
        if old(slots.previous) { slots.previous = nil; slots.ending = nil }
        if old(slots.replaced) { slots.replaced = nil }
        if let undoSlots, undoSlots.all.contains(where: { old($0) }) { self.undoSlots = nil }
        if slots.current == nil || slots.next == nil { needsCheck = false }
        if let suggestion, now.timeIntervalSince(suggestion.at) >= lifetime { self.suggestion = nil }
        dropUnusedDetails()
    }

    // MARK: Evidência da tela

    /// O que mudou depois de uma leitura confirmada do painel.
    enum Change: Equatable {
        case none
        case tripStarted(UUID)
        /// A atual terminou e a próxima assumiu.
        case advanced(from: UUID?, to: UUID)
        /// A atual terminou e o app não sabe qual corrida começou.
        case ended(UUID)
    }

    /// A viagem de uma corrida está em andamento na tela, com leitura recente.
    func inTrip(_ now: Date = .now) -> Bool {
        stage == .toDestination && (stageAt.map { (0..<Self.stageFreshness).contains(now.timeIntervalSince($0)) } ?? false)
    }

    /// `stage` já confirmada por `StageFilter`. A etapa gravada sobrevive a queda da captura e a reinício do app.
    mutating func observe(_ new: Stage, minutes: Double?, at now: Date) -> Change {
        let wasInTrip = inTrip(now)
        let pickupJustSeen = stage == .toPickup
            && (stageAt.map { (0...Self.startGap).contains(now.timeIntervalSince($0)) } ?? false)
        if lostTrack(now) || (new == .toDestination && tripLooksDifferent(minutes, at: now)) { needsCheck = true }
        defer {
            let same = stage == new && fresh(now)
            if !same { stageSince = now }
            stageMinutes = minutes ?? (same ? stageMinutes : nil)
            stage = new
            stageAt = now
        }
        // Uma corrida inteira pode ter passado sem ser vista. Só o motorista diz qual é a atual.
        guard !needsCheck else { return .none }
        switch new {
        case .toDestination:
            guard let id = slots.current, var detail = details[id.uuidString] else { return .none }
            if detail.waitsForPickup, detail.source == .screen { details[id.uuidString]?.tripWhileWaiting = true }
            guard !detail.waitsForPickup, detail.tripStartedAt == nil else { return .none }
            detail.tripStartedAt = now
            detail.tripStartSeen = pickupJustSeen
            details[id.uuidString] = detail
            return .tripStarted(id)
        case .toPickup:
            // "Encontro com" depois de a atual já ter viajado: é outra corrida.
            if let id = slots.current, details[id.uuidString]?.tripStartedAt != nil {
                return finish(id, at: now)
            }
            if let id = slots.current {
                // Pode ser o embarque dela ou já o da próxima: a viagem que passou não tem dono conhecido.
                if slots.next != nil, details[id.uuidString]?.tripWhileWaiting == true {
                    needsCheck = true
                    return .none
                }
                details[id.uuidString, default: Detail()].waitsForPickup = false
                details[id.uuidString]?.tripWhileWaiting = false
                if details[id.uuidString]?.pickupSeenAt == nil { details[id.uuidString]?.pickupSeenAt = now }
                return .none
            }
            // Ninguém fixou a atual, mas havia uma viagem na tela e a próxima está guardada.
            if wasInTrip, let id = slots.next {
                advance(automatic: true, now: now)
                details[id.uuidString, default: Detail()].pickupSeenAt = now
                return .advanced(from: nil, to: id)
            }
            return .none
        }
    }

    private mutating func finish(_ id: UUID, at now: Date) -> Change {
        // O embarque desta nunca foi visto e não há próxima: a viagem que passou pode ter sido de outra corrida, e
        // este "Encontro com" pode ser o dela. Na dúvida o endereço continua no lugar.
        let detail = details[id.uuidString]
        // Resposta dada pouco antes de a anterior acabar: o resto da viagem dela parece uma viagem curta desta.
        if let detail, detail.tripConfirmed, detail.pickupSeenAt == nil, let started = detail.tripStartedAt,
           now.timeIntervalSince(started) < Self.startGap {
            if slots.next != nil { needsCheck = true; return .none }
            details[id.uuidString]?.forgetTrip()
            details[id.uuidString]?.pickupSeenAt = now
            return .none
        }
        guard slots.next != nil || detail?.pickupSeenAt != nil || detail?.tripConfirmed == true else {
            details[id.uuidString]?.forgetTrip()
            details[id.uuidString]?.pickupSeenAt = now
            return .none
        }
        advance(automatic: true, now: now)
        guard let newCurrent = slots.current else { return .ended(id) }
        details[newCurrent.uuidString, default: Detail()].pickupSeenAt = now
        return .advanced(from: id, to: newCurrent)
    }

    /// A tela mostrou o aceite desta oferta. Só ocupa espaço vazio. Devolve true se guardou.
    @discardableResult
    mutating func acceptedOnScreen(_ id: UUID, readAt: Date, at now: Date) -> Bool {
        if slots.current == id || slots.next == id {
            var detail = details[id.uuidString] ?? Detail()
            guard detail.acceptedAt == nil else { return false }
            detail.acceptedAt = now
            // Fixada antes do aceite e sem embarque visto: a viagem que está na tela é de outra corrida.
            if slots.current == id, detail.pickupSeenAt == nil { detail.forgetTrip(); detail.waitsForPickup = true }
            details[id.uuidString] = detail
            return false
        }
        let asNext: Bool
        if slots.current == nil, slots.next == nil, !inTrip(now) { asNext = false }
        else if slots.next == nil { asNext = true }
        else {
            suggestion = Suggestion(id: id, at: now, seenOnScreen: true)
            return false
        }
        assign(id, asNext: asNext, readAt: readAt, source: .screen, now: now)
        details[id.uuidString]?.acceptedAt = now
        return true
    }

    mutating func suggest(_ id: UUID, seenOnScreen: Bool = false, at now: Date) {
        // Uma corrida que já saiu só volta como sugestão se a própria tela mostrou o aceite de novo.
        guard !(seenOnScreen ? [slots.current, slots.next].compactMap { $0 } : slots.all).contains(id) else { return }
        suggestion = Suggestion(id: id, at: now, seenOnScreen: seenOnScreen)
    }

    struct Candidate: Equatable { let id: UUID; let readAt: Date; let pickupKm: Double }

    /// "Encontro com" acabou de aparecer: a oferta recente cuja busca combina com a distância do painel.
    /// Só serve para sugerir, e só quando UMA oferta combina. Duas parecidas não dizem nada.
    static func likelyAccepted(_ candidates: [Candidate], remainingKm: Double?, now: Date) -> UUID? {
        guard let remainingKm else { return nil }
        let matches = candidates.filter {
            let age = now.timeIntervalSince($0.readAt)
            return age >= 0 && age <= 120 && remainingKm <= $0.pickupKm + 0.3 && remainingKm >= $0.pickupKm - 0.6
        }
        return matches.count == 1 ? matches[0].id : nil
    }

    // MARK: Interno

    private func fresh(_ now: Date) -> Bool {
        stageAt.map { (0..<Self.stageFreshness).contains(now.timeIntervalSince($0)) } ?? false
    }

    /// Mais que isto sem o painel do embarque e o começo da viagem não foi visto.
    private static let startGap: TimeInterval = 180

    /// Duas corridas guardadas e nada visto, lido ou tocado há mais de 30 min.
    private func lostTrack(_ now: Date) -> Bool {
        guard slots.current != nil, slots.next != nil else { return false }
        let seen = [stageAt, changedAt, detail(slots.current)?.readAt, detail(slots.next)?.readAt].compactMap { $0 }.max()
        return seen.map { now.timeIntervalSince($0) >= Self.stageFreshness } ?? false
    }

    /// Depois de um vão sem ver o painel, "Destino de" com mais tempo do que faltava, ou muito depois da hora de a
    /// viagem acabar, pode já ser a viagem da próxima.
    private func tripLooksDifferent(_ minutes: Double?, at now: Date) -> Bool {
        guard slots.current != nil, slots.next != nil, stage == .toDestination, let stageAt, let left = stageMinutes,
              closedAt.map({ $0 <= stageAt }) ?? true else { return false }
        let gap = now.timeIntervalSince(stageAt)
        guard gap >= Self.startGap else { return false }
        return minutes.map { $0 > left + 2 } ?? false || gap / 60 > left + 10
    }

    private mutating func remember(automatic: Bool = false, at now: Date) {
        undoSlots = slots
        undoWasAutomatic = automatic
        needsCheck = false
        changedAt = now
    }

    private mutating func retire(_ id: UUID, _ ending: Ending) {
        guard ending != .replaced else { slots.replaced = id; return }
        slots.previous = id
        slots.ending = ending
    }

    private mutating func dropUnusedDetails() {
        let used = Set((slots.all + (undoSlots?.all ?? [])).map(\.uuidString))
        details = details.filter { used.contains($0.key) }
    }
}

/// Uma leitura solta não muda a corrida. A etapa só vale com duas leituras iguais separadas por 2 a 30 s.
struct StageFilter: Equatable {
    private(set) var pending: (stage: NavigationReading.Stage, at: Date)?
    static let gap: ClosedRange<TimeInterval> = 2...30

    static func == (a: Self, b: Self) -> Bool { a.pending?.stage == b.pending?.stage && a.pending?.at == b.pending?.at }

    mutating func confirm(_ stage: NavigationReading.Stage, at now: Date) -> Bool {
        guard let pending, pending.stage == stage else { self.pending = (stage, now); return false }
        let elapsed = now.timeIntervalSince(pending.at)
        if elapsed < Self.gap.lowerBound, elapsed >= 0 { return false }
        self.pending = (stage, now)
        return Self.gap.contains(elapsed)
    }
}

/// Estado da corrida para a tela. Cada um diz de onde veio. Sem evidência, o estado fica de fora.
enum RidePhase: Equatable {
    case available
    case offerReceived
    case possiblyAccepted
    case accepted
    case toPickup
    /// Deduzido da distância: a Uber ainda não mostrou ao leitor um texto próprio de espera.
    case nearPickup
    case inTrip
    case nextOffered
    case nextConfirmed
    case ended

    static func resolve(queue: DestinationQueue, reading: NavigationReading?, readingAt: Date?,
                        lastOfferAt: Date?, now: Date = .now) -> RidePhase {
        let fresh = readingAt.map { (0..<DestinationQueue.stageFreshness).contains(now.timeIntervalSince($0)) } ?? false
        // Encerrada ou trocada à mão depois da última leitura: aquele painel era da corrida que saiu.
        let outdated = readingAt.flatMap { at in queue.closedAt.map { at <= $0 } } ?? false
        let offerOnScreen = lastOfferAt.map { (0..<60).contains(now.timeIntervalSince($0)) } ?? false
        if fresh, !outdated, let reading {
            if reading.stage == .toDestination {
                if queue.next != nil { return .nextConfirmed }
                return offerOnScreen ? .nextOffered : .inTrip
            }
            // A leitura que gerou a sugestão é esta mesma: o pedido de confirmação vem na frente.
            if queue.suggestion != nil, queue.current == nil { return .possiblyAccepted }
            if let km = reading.km, km <= 0.1 { return .nearPickup }
            return .toPickup
        }
        if queue.suggestion != nil { return .possiblyAccepted }
        if queue.current != nil { return .accepted }
        if offerOnScreen { return .offerReceived }
        if queue.previous != nil { return .ended }
        return .available
    }

    var label: String {
        switch self {
        case .available: "Nenhuma corrida guardada"
        case .offerReceived: "Oferta na tela"
        case .possiblyAccepted: "Possível aceite, confirme"
        case .accepted: "Corrida guardada"
        case .toPickup: "A caminho do embarque"
        case .nearPickup: "Perto do embarque, chegando ou aguardando"
        case .inTrip: "Viagem em andamento"
        case .nextOffered: "Viagem em andamento, oferta na tela"
        case .nextConfirmed: "Viagem em andamento, próxima guardada"
        case .ended: "Corrida encerrada"
        }
    }
}
