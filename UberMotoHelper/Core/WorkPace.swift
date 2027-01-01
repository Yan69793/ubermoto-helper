import Foundation

/// Ritmo de trabalho medido só pelas viagens concluídas (v1). Não usa ofertas nem turnos.
///
/// Regras, as mesmas de `ferramentas/porte_ritmo.py`, que confere o gabarito com o histórico real:
/// - Só viagens de `minFare` ou mais. Abaixo disso o portal registra cancelamento e taxa.
/// - Cada viagem ocupa [início, início + `tail`]. A seguinte entra na mesma sessão se começa até
///   `joinGap` depois do fim da anterior (início dela + `tail`). Passou disso, abre sessão nova.
/// - Horas e bruto pertencem ao mês pelo dia lógico do início da sessão (início menos `dayStartHour`),
///   para a madrugada da virada do mês não pôr as horas num mês e o valor no outro.
/// - O R$/h é bruto e teto: espera sem corrida fora das sessões não entra.
///
/// - v2: as faixas e o resumo da janela podem ser filtrados por grupo do dia lógico do início da sessão
///   (Seg a Qui, Sex a Dom). A madrugada de sábado até 5h conta como sexta.
///
/// Toda função que depende de dia, hora ou mês recebe o `Calendar`. `sessions` só usa tempo absoluto.
enum WorkPace {
    static let minFare = 5.0
    static let tail: TimeInterval = 15 * 60
    static let joinGap: TimeInterval = 45 * 60
    static let dayStartHour = 5
    static let windowDays = 56
    static let minBandHours = 3.0
    /// Limites das faixas horárias, em horas do relógio local.
    static let bandEdges = [0, 3, 6, 10, 17, 21, 24]

    enum DayGroup: String, CaseIterable, Identifiable, Sendable {
        case all, monToThu, friToSun

        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: "Todos"
            case .monToThu: "Seg a Qui"
            case .friToSun: "Sex a Dom"
            }
        }

        /// `weekday` do Foundation, 1 = domingo e 7 = sábado em qualquer calendário e qualquer `firstWeekday`.
        func contains(weekday: Int) -> Bool {
            switch self {
            case .all: true
            case .monToThu: (2...5).contains(weekday)
            case .friToSun: weekday == 6 || weekday == 7 || weekday == 1
            }
        }

        /// Grupo do dia lógico de `date` (Seg a Qui ou Sex a Dom, nunca Todos).
        static func of(_ date: Date, calendar: Calendar) -> DayGroup {
            let weekday = calendar.component(.weekday, from: WorkPace.logicalDay(date, calendar: calendar))
            return DayGroup.monToThu.contains(weekday: weekday) ? .monToThu : .friToSun
        }
    }

    struct Session: Equatable, Sendable {
        var start: Date
        var lastTripStart: Date
        var gross: Double
        var trips: Int
        var tripStarts: [Date]
        var tripFares: [Double]

        var end: Date { lastTripStart.addingTimeInterval(WorkPace.tail) }
        var hours: Double { end.timeIntervalSince(start) / 3600 }
    }

    struct MonthPace: Equatable, Sendable {
        var days = 0
        var hours = 0.0
        var gross = 0.0
        var trips = 0
        var hoursPerDay: Double? { days > 0 ? hours / Double(days) : nil }
        var grossPerHour: Double? { hours > 0 ? gross / hours : nil }
    }

    struct Band: Equatable, Sendable, Identifiable {
        var startHour: Int
        var endHour: Int
        var hours = 0.0
        var gross = 0.0
        var trips = 0
        var id: Int { startHour }
        var width: Double { Double(endHour - startHour) }
        var grossPerHour: Double? { hours > 0 ? gross / hours : nil }
        /// Menos de `minBandHours` horas medidas: aparece, mas não pode ser a melhor faixa.
        var isSmallSample: Bool { hours < WorkPace.minBandHours }
        var label: String { String(format: "%02dh a %02dh", startHour, endHour) }
    }

    struct BandReport: Equatable, Sendable {
        /// Sessões que começam em [start, end). end é o agora.
        var window: DateInterval
        var group: DayGroup = .all
        var sessions = 0
        var bands: [Band]
        var hours: Double { bands.reduce(0) { $0 + $1.hours } }
        var gross: Double { bands.reduce(0) { $0 + $1.gross } }
        var grossPerHour: Double? { hours > 0 ? gross / hours : nil }
        var best: Band? {
            bands.filter { !$0.isSmallSample && $0.grossPerHour != nil }
                .max { ($0.grossPerHour ?? 0) < ($1.grossPerHour ?? 0) }
        }
    }

    struct Plan: Equatable, Sendable {
        var remaining: Double
        var daysLeft: Int
        var hoursAtAverage: Double
        var best: Band?
        var hoursAtBest: Double?
        var hoursPerDayAtAverage: Double { hoursAtAverage / Double(daysLeft) }
        var hoursPerDayAtBest: Double? { hoursAtBest.map { $0 / Double(daysLeft) } }
        /// As horas por dia na melhor faixa cabem na largura dela.
        var fitsInBestBand: Bool? {
            guard let perDay = hoursPerDayAtBest, let best else { return nil }
            return perDay <= best.width
        }
    }

    /// Agrupa as viagens em sessões, em ordem de início.
    static func sessions(_ trips: [TripFigure]) -> [Session] {
        var out: [Session] = []
        for trip in trips.filter({ $0.fare >= minFare && $0.fare.isFinite }).sorted(by: { $0.date < $1.date }) {
            if var last = out.last, trip.date.timeIntervalSince(last.end) <= joinGap {
                last.lastTripStart = trip.date
                last.gross += trip.fare
                last.trips += 1
                last.tripStarts.append(trip.date)
                last.tripFares.append(trip.fare)
                out[out.count - 1] = last
            } else {
                out.append(Session(start: trip.date, lastTripStart: trip.date, gross: trip.fare, trips: 1,
                                   tripStarts: [trip.date], tripFares: [trip.fare]))
            }
        }
        return out
    }

    /// Dia de trabalho: o que começa antes das `dayStartHour` horas conta para o dia anterior.
    static func logicalDay(_ date: Date, calendar: Calendar) -> Date {
        let shifted = calendar.date(byAdding: .hour, value: -dayStartHour, to: date) ?? date
        return calendar.startOfDay(for: shifted)
    }

    /// Recorta as sessões em `now` e tira as viagens posteriores. Dá o mesmo que reagrupar só as viagens até
    /// `now`, porque cada sessão depende só das viagens anteriores. Permite agrupar uma vez e reaproveitar.
    static func clipped(_ sessions: [Session], at now: Date) -> [Session] {
        sessions.compactMap { session in
            guard session.start <= now else { return nil }
            guard session.lastTripStart > now else { return session }
            let keep = session.tripStarts.prefix { $0 <= now }.count
            var cut = session
            cut.tripStarts = Array(session.tripStarts.prefix(keep))
            cut.tripFares = Array(session.tripFares.prefix(keep))
            cut.lastTripStart = cut.tripStarts.last ?? session.start
            cut.trips = keep
            cut.gross = cut.tripFares.reduce(0, +)
            return cut
        }
    }

    /// Soma das sessões cujo dia lógico de início satisfaz `belongs`.
    private static func pace(_ sessions: [Session], calendar: Calendar, where belongs: (Date) -> Bool) -> MonthPace {
        let picked = sessions.filter { belongs(logicalDay($0.start, calendar: calendar)) }
        var pace = MonthPace()
        pace.days = Set(picked.map { logicalDay($0.start, calendar: calendar) }).count
        pace.hours = picked.reduce(0) { $0 + $1.hours }
        pace.gross = picked.reduce(0) { $0 + $1.gross }
        pace.trips = picked.reduce(0) { $0 + $1.trips }
        return pace
    }

    /// Mês do dia lógico de `now`, com as sessões cujo início cai nele. Viagens depois de `now` ficam fora.
    /// `sessions` é a saída de `sessions(_:)`, calculada uma vez.
    static func month(sessions: [Session], now: Date, calendar: Calendar) -> MonthPace {
        let ref = logicalDay(now, calendar: calendar)
        return pace(clipped(sessions, at: now), calendar: calendar) {
            calendar.isDate($0, equalTo: ref, toGranularity: .month)
        }
    }

    static func month(trips: [TripFigure], now: Date, calendar: Calendar) -> MonthPace {
        month(sessions: sessions(trips), now: now, calendar: calendar)
    }

    /// O turno do dia lógico de `now` até agora (a madrugada até `dayStartHour` conta no dia anterior).
    static func today(sessions: [Session], now: Date, calendar: Calendar) -> MonthPace {
        let ref = logicalDay(now, calendar: calendar)
        return pace(clipped(sessions, at: now), calendar: calendar) { $0 == ref }
    }

    /// Faixas horárias nas sessões que começam nos `windowDays` dias antes de `now`, só as do `group`
    /// pelo dia lógico do início. Horas repartidas pelo relógio, bruto pela hora de início de cada viagem.
    /// Viagens depois de `now` ficam fora.
    static func bands(sessions all: [Session], now: Date, calendar: Calendar, group: DayGroup = .all) -> BandReport {
        let start = calendar.date(byAdding: .day, value: -windowDays, to: now) ?? now
        var report = BandReport(
            window: DateInterval(start: min(start, now), end: now),
            group: group,
            bands: zip(bandEdges, bandEdges.dropFirst()).map { Band(startHour: $0, endHour: $1) }
        )
        func index(_ date: Date) -> Int {
            let hour = calendar.component(.hour, from: date)
            return bandEdges.dropFirst().firstIndex { hour < $0 }.map { $0 - 1 } ?? report.bands.count - 1
        }
        for session in clipped(all, at: now) where session.start >= start && session.start < now
            && group.contains(weekday: calendar.component(.weekday, from: logicalDay(session.start, calendar: calendar))) {
            report.sessions += 1
            for (date, fare) in zip(session.tripStarts, session.tripFares) {
                report.bands[index(date)].gross += fare
                report.bands[index(date)].trips += 1
            }
            var t = session.start
            while t < session.end {
                // Corta no fim da hora do relógio: a faixa só muda em hora cheia.
                let hourEnd = calendar.dateInterval(of: .hour, for: t)?.end ?? session.end
                let next = min(max(hourEnd, t.addingTimeInterval(1)), session.end)
                report.bands[index(t)].hours += next.timeIntervalSince(t) / 3600
                t = next
            }
        }
        return report
    }

    static func bands(trips: [TripFigure], now: Date, calendar: Calendar, group: DayGroup = .all) -> BandReport {
        bands(sessions: sessions(trips), now: now, calendar: calendar, group: group)
    }

    /// Início do dia lógico de `now` (às `dayStartHour` horas).
    static func dayStart(_ now: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .hour, value: dayStartHour, to: logicalDay(now, calendar: calendar)) ?? now
    }

    /// Histórico do grupo do dia lógico de `now`, nos `windowDays` dias antes do início desse dia lógico.
    /// O turno de hoje fica fora, para comparar o dia com o histórico sem contar ele mesmo.
    /// `group` do relatório diz qual grupo é o de hoje.
    static func todayReference(sessions: [Session], now: Date, calendar: Calendar, group: DayGroup? = nil) -> BandReport {
        bands(sessions: sessions, now: dayStart(now, calendar: calendar), calendar: calendar,
              group: group ?? DayGroup.of(now, calendar: calendar))
    }

    static func todayReference(trips: [TripFigure], now: Date, calendar: Calendar) -> BandReport {
        todayReference(sessions: sessions(trips), now: now, calendar: calendar)
    }

    /// Quanto falta para a meta bruta do mês e quantas horas isso pede, a partir do mês e da janela inteira
    /// (`report` sem grupo) já calculados. nil sem meta (0, negativa ou inválida), com a meta batida ou sem
    /// histórico na janela.
    static func plan(goal: Double, month: MonthPace, report: BandReport, now: Date, calendar: Calendar) -> Plan? {
        guard goal.isFinite, goal > 0, report.group == .all else { return nil }
        let remaining = goal - month.gross
        guard remaining > 0 else { return nil }
        guard let average = report.grossPerHour, average > 0 else { return nil }
        let ref = logicalDay(now, calendar: calendar)
        guard let daysInMonth = calendar.range(of: .day, in: .month, for: ref)?.count else { return nil }
        let daysLeft = daysInMonth - calendar.component(.day, from: ref) + 1
        guard daysLeft > 0 else { return nil }
        let best = report.best
        return Plan(remaining: remaining, daysLeft: daysLeft, hoursAtAverage: remaining / average,
                    best: best, hoursAtBest: best?.grossPerHour.map { remaining / $0 })
    }

    static func plan(goal: Double, trips: [TripFigure], now: Date, calendar: Calendar) -> Plan? {
        let all = sessions(trips)
        return plan(goal: goal, month: month(sessions: all, now: now, calendar: calendar),
                    report: bands(sessions: all, now: now, calendar: calendar), now: now, calendar: calendar)
    }
}
