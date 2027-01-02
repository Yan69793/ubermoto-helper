import SwiftData
import SwiftUI
import MapKit

struct ShiftView: View {
    @Query(sort: \TripRecord.date, order: .reverse) private var records: [TripRecord]
    @AppStorage(SettingsKeys.costPerKm) private var cost = 0.40
    @AppStorage("workShifts.v1") private var saved = Data()
    @AppStorage("workShiftGrossTarget") private var target = 0.0
    @AppStorage("nmax.next") private var nextService = 0.0
    @Environment(MonitorController.self) private var monitor
    /// Decidido ao salvar e mostrado quando a folha fecha: duas telas ao mesmo tempo, o iOS descarta uma.
    @State private var afterSave: ShiftChange?
    @State private var offerCapture = false
    @State private var editing: WorkShift?
    @State private var message: String?

    private var shifts: [WorkShift]? {
        if saved.isEmpty { return [] }
        return try? JSONDecoder().decode([WorkShift].self, from: saved)
    }

    private var samples: [ShiftStats.Sample] {
        records.map { .init(trip: $0.figure, origin: $0.originBairro, destination: $0.destinationBairro, assumedDay: $0.assumedDay) }
    }

    var body: some View {
        // Agrupa as viagens uma vez por atualização do histórico. Os relógios de 60 s só recortam e somam.
        let paceSessions = WorkPace.sessions(records.map(\.figure))
        NavigationStack {
            List {
                if let shifts {
                    if let service = MaintenanceReminder.message(next: nextService, odometer: MaintenanceReminder.odometer(shifts)) {
                        Label(service, systemImage: "wrench.and.screwdriver.fill").font(.headline).foregroundStyle(.orange)
                    }
                    if let active = shifts.first(where: { $0.end == nil }) {
                        Section("Em andamento") {
                            TimelineView(.periodic(from: .now, by: 60)) { tick in
                                ShiftSummary(shift: active, samples: samples, now: tick.date)
                            }
                            Button("Encerrar turno") {
                                var closed = active
                                closed.end = .now
                                editing = closed
                            }
                        }
                    } else {
                        Button("Iniciar turno") { editing = WorkShift(start: .now, costPerKm: cost) }
                    }
                    Section("Histórico de turnos") {
                        ForEach(shifts.filter { $0.end != nil }) { shift in
                            DisclosureGroup(shift.start.formatted(date: .abbreviated, time: .shortened)) {
                                ShiftSummary(shift: shift, samples: samples, now: .now)
                                Button("Corrigir horários e odômetro") { editing = shift }
                            }
                        }
                        Button("Registrar turno anterior") {
                            editing = WorkShift(start: .now, end: .now, costPerKm: cost)
                        }
                    }
                } else {
                    Text("Não foi possível ler os turnos salvos. Os registros foram preservados.")
                }
                Section {
                    NavigationLink("Aprendizado") { LearningView() }
                    NavigationLink("Tempos da 99 Food") { FoodTimingView() }
                    NavigationLink("Tempos medidos no Uber") { RideTimingView() }
                    NavigationLink("Inteligência e mapa") {
                        ShiftInsights(samples: samples, cost: cost)
                    }
                } footer: {
                    Text("Só entram viagens concluídas importadas no Histórico. Importar depois atualiza os turnos pelo horário de início de cada viagem.")
                }
                MonthPaceSection(sessions: paceSessions)
                MonthSummary(samples: samples)
                Section("Meta bruta diária") {
                    HStack {
                        Text("Meta em reais")
                        TextField("Sem meta", value: $target, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    TimelineView(.periodic(from: .now, by: 60)) { tick in
                        let today = samples.filter { Calendar.current.isDate($0.trip.date, inSameDayAs: tick.date) }
                        let gross = ShiftStats(today, cost: cost).gross
                        // Uma pilha à esquerda: sem ela a List centraliza as linhas que vêm do DayReference.
                        VStack(alignment: .leading, spacing: 6) {
                            LabeledContent("Hoje, desde 0h", value: gross.brl)
                            if target > 0 {
                                ProgressView(value: min(max(0, gross), target), total: target)
                                LabeledContent("Faltam", value: max(0, target - gross).brl)
                            }
                            DayReference(sessions: paceSessions, now: tick.date)
                        }
                    }
                }
            }
            .navigationTitle("Meu turno")
            .sheet(item: $editing, onDismiss: finishSave) { shift in
                ShiftEditor(shift: shift, existing: shifts ?? []) { changed in
                    guard let shifts, let data = try? JSONEncoder().encode(
                        ([changed] + shifts.filter { $0.id != changed.id }).sorted { $0.start > $1.start }
                    ) else {
                        message = "Não foi possível salvar o turno."
                        editing = nil
                        return
                    }
                    afterSave = ShiftChange(before: shifts, saved: changed)
                    saved = data
                    editing = nil
                }
            }
            .confirmationDialog("Ligar a leitura das ofertas agora?", isPresented: $offerCapture, titleVisibility: .visible) {
                Button("Ligar") { Task { await monitor.start() } }
                Button("Agora não", role: .cancel) {}
            } message: {
                Text("O iPhone pede para você escolher a tela.")
            }
            .alert("Turno", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: { Text(message ?? "") }
        }
    }

    private func finishSave() {
        switch afterSave {
        case .opened where !monitor.isRunning: offerCapture = true
        // Captura esquecida ligada gasta bateria e lê a tela fora do trabalho.
        // Captura caída também conta: sem o Parar, um desbloqueio logo depois a religaria fora do turno, e as repetições
        // de "Captura parou" tocariam depois do trabalho. Encerrada pelo sistema, a captura já está em `.idle`.
        case .closed:
            let wasRunning = monitor.isRunning
            monitor.stop()
            if wasRunning { message = "Turno encerrado e leitura das ofertas desligada." }
        default: break
        }
        afterSave = nil
    }
}

private struct ShiftEditor: View {
    @State var shift: WorkShift
    let existing: [WorkShift]
    let save: (WorkShift) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Início", selection: $shift.start, in: ...Date.now)
                if let end = shift.end {
                    DatePicker("Fim", selection: Binding(get: { end }, set: { shift.end = $0 }), in: ...Date.now)
                }
                Section {
                    TextField("Odômetro inicial (km)", value: $shift.initialKm, format: .number)
                    if shift.end != nil {
                        TextField("Odômetro final (km)", value: $shift.finalKm, format: .number)
                    }
                } header: {
                    Text("Odômetro opcional")
                } footer: {
                    Text("Com as duas leituras calculamos o custo de todo o percurso a \(shift.costPerKm.brl)/km. Confirme que importou todas as viagens.")
                }.keyboardType(.decimalPad)
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(shift.end == nil ? "Abrir turno" : "Fechar turno")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        // O histórico importado tem precisão de minuto. Não deixe segundos invisíveis
                        // excluir uma viagem cujo início coincide com a hora exibida.
                        let calendar = Calendar.current
                        shift.start = calendar.dateInterval(of: .minute, for: shift.start)?.start ?? shift.start
                        if let end = shift.end {
                            shift.end = calendar.dateInterval(of: .minute, for: end)?.start ?? end
                        }
                        if let end = shift.end, end <= shift.start {
                            error = "O fim deve ser posterior ao início."
                        } else if existing.contains(where: { $0.id != shift.id && shift.overlaps($0) }) {
                            error = "Esse intervalo coincide com outro turno."
                        } else if (shift.initialKm ?? 0) < 0 || (shift.finalKm != nil && shift.distance == nil) {
                            error = "Confira os dois valores do odômetro."
                        } else { save(shift) }
                    }
                }
            }
        }
    }
}

private struct ShiftSummary: View {
    let shift: WorkShift
    let samples: [ShiftStats.Sample]
    let now: Date

    var body: some View {
        let stats = ShiftStats(samples.filter { shift.contains($0.trip.date, now: now) }, cost: shift.costPerKm)
        let seconds = (shift.end ?? now).timeIntervalSince(shift.start)
        LabeledContent("Início", value: shift.start.formatted(date: .abbreviated, time: .shortened))
        if let end = shift.end {
            LabeledContent("Fim", value: end.formatted(date: .abbreviated, time: .shortened))
        }
        LabeledContent("Tempo total", value: "\((seconds / 3600).br(2)) h")
        LabeledContent("Bruto de \(stats.count) viagens", value: stats.gross.brl)
        if stats.assumed > 0 { Text("Dia escolhido na importação em \(stats.assumed) viagens.").font(.caption) }
        if stats.kmCount > 0 {
            LabeledContent("Km pagos em \(stats.kmCount) viagens", value: stats.knownKm.br())
        }
        if let distance = shift.distance {
            LabeledContent("Km no odômetro", value: distance.br())
            LabeledContent("Custo estimado", value: (distance * shift.costPerKm).brl)
            if let net = shift.net(for: stats), seconds > 0 {
                LabeledContent("Líquido estimado", value: net.brl)
                LabeledContent("Por hora de turno", value: (net * 3600 / seconds).brl)
            } else { Text("Confira o odômetro e as viagens importadas para calcular o líquido.") }
        }
        if stats.count > 0 && stats.timedCount == stats.count && seconds >= stats.paidSeconds {
            LabeledContent("Fora de viagem", value: "\(((seconds - stats.paidSeconds) / 3600).br(2)) h")
            Text("Inclui deslocamentos, pausas e espera. Depende da importação completa.").font(.caption)
        }
        Text("Pausas entram no turno. Não há registro separado de espera.").font(.caption).foregroundStyle(.secondary)
    }
}

private struct ShiftInsights: View {
    let samples: [ShiftStats.Sample]
    let cost: Double
    @State private var dimension = ShiftStats.Dimension.origin
    @State private var days = 0
    @State private var hour: Int = -1
    @State private var weekday = 0

    private var calendar: Calendar {
        var c = Calendar.current
        c.locale = Locale(identifier: "pt_BR")
        return c
    }

    var body: some View {
        let c = calendar
        let start = c.date(byAdding: .day, value: 1 - days, to: c.startOfDay(for: .now)) ?? .now
        let filtered = samples.filter {
            (days == 0 || $0.trip.date >= start)
            && (hour < 0 || c.component(.hour, from: $0.trip.date) == hour)
            && (weekday == 0 || c.component(.weekday, from: $0.trip.date) == weekday)
        }
        let stats = ShiftStats(filtered, cost: cost)
        let groups = ShiftStats.grouped(filtered, by: dimension, cost: cost, calendar: c)
        List {
            Section {
                Picker("Período", selection: $days) {
                    Text("Tudo").tag(0)
                    Text("7 dias").tag(7)
                    Text("30 dias").tag(30)
                }
                Picker("Dia", selection: $weekday) {
                    Text("Todos").tag(0)
                    ForEach(1...7, id: \.self) { day in Text(c.weekdaySymbols[day - 1]).tag(day) }
                }
                Picker("Hora de início", selection: $hour) {
                    Text("Todas").tag(-1)
                    ForEach(0..<24, id: \.self) { h in Text("\(h)h").tag(h) }
                }
                Picker("Agrupar", selection: $dimension) {
                    ForEach(ShiftStats.Dimension.allCases, id: \.self) { d in Text(d.rawValue).tag(d) }
                }.pickerStyle(.segmented)
            } footer: {
                Text("\(stats.count) viagens, \(stats.completeCount) com km e tempo. Dia escolhido na importação em \(stats.assumed). Margem por hora paga usa só viagens completas a \(cost.brl)/km, sem busca, volta ou espera. Não mede demanda.")
            }
            if dimension == .origin || dimension == .destination {
                NeighborhoodMap(groups: groups, total: stats.count)
            }
            if groups.isEmpty { Text("Sem dados para este agrupamento.") }
            ForEach(groups) { group in
                VStack(alignment: .leading) {
                    LabeledContent(group.id, value: group.stats.gross.brl)
                    Text("\(group.stats.count) viagens, \(group.stats.completeCount) completas").font(.caption)
                    if let rate = group.stats.marginPerPaidHour {
                        Text("Margem por hora paga \(rate.brl)").font(.subheadline)
                    }
                }
            }
        }
        .navigationTitle("Inteligência")
    }
}

private struct NeighborhoodMap: View {
    let groups: [ShiftStats.Group]
    let total: Int

    var body: some View {
        let mapped = groups.filter { ShiftStats.centers[ShiftStats.key($0.id)] != nil }
        Section {
            if !mapped.isEmpty {
                Map {
                    ForEach(mapped) { group in
                        if let center = ShiftStats.centers[ShiftStats.key(group.id)] {
                            Annotation(group.id, coordinate: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude)) {
                                VStack(spacing: 0) {
                                    Text(group.stats.marginPerPaidHour?.brl ?? "Sem taxa").bold()
                                    Text("\(group.stats.completeCount) de \(group.stats.count)")
                                }
                                .font(.caption).padding(5).background(.regularMaterial, in: .capsule)
                            }
                        }
                    }
                }.frame(height: 325).id(mapped.map(\.id))
            }
        } header: {
            Text("Margem por hora paga")
        } footer: {
            Text("\(mapped.reduce(0) { $0 + $1.stats.count }) de \(total) viagens no mapa. Pontos médios de bairros da Prefeitura do Rio. Município presumido pelo nome do bairro. A fração mostra viagens completas sobre o total. Poucas observações limitam a comparação.")
        }
    }
}

/// Horas, R$/h por faixa e quanto falta para a meta bruta do mês. Regras em Core/WorkPace.swift.
private struct MonthPaceSection: View {
    let sessions: [WorkPace.Session]
    /// 0 = sem meta, como a meta diária. Vazio, negativo ou inválido volta a 0.
    @AppStorage("monthGrossGoal") private var goal = 0.0
    /// Só filtra a lista de faixas. O plano da meta usa sempre a janela inteira.
    @State private var group = WorkPace.DayGroup.all

    private var goalField: Binding<Double?> {
        Binding(
            get: { goal.isFinite && goal > 0 ? goal : nil },
            set: { value in
                if let value, value.isFinite, value > 0 { goal = value } else { goal = 0 }
            }
        )
    }

    var body: some View {
        Section {
            HStack {
                Text("Meta bruta do mês")
                TextField("Sem meta", value: goalField, format: .number)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            }
            TimelineView(.periodic(from: .now, by: 60)) { tick in
                let cal = Calendar.current
                let month = WorkPace.month(sessions: sessions, now: tick.date, calendar: cal)
                let report = WorkPace.bands(sessions: sessions, now: tick.date, calendar: cal)
                let filtered = group == .all ? report : WorkPace.bands(sessions: sessions, now: tick.date, calendar: cal, group: group)
                let validGoal = goal.isFinite && goal > 0 ? goal : 0
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Bruto do mês, por dia de trabalho", value: month.gross.brl)
                    LabeledContent("Horas em sessão", value: "\(month.hours.br(1)) h em \(month.days) dias")
                    if let perDay = month.hoursPerDay {
                        LabeledContent("Média por dia trabalhado", value: "\(perDay.br(2)) h")
                    }
                    if let rate = month.grossPerHour {
                        LabeledContent("Bruto por hora no mês", value: "\(rate.brl)/h")
                    }
                    if validGoal > 0 {
                        if let plan = WorkPace.plan(goal: validGoal, month: month, report: report, now: tick.date, calendar: cal) {
                            ProgressView(value: min(max(0, month.gross), validGoal), total: validGoal)
                            LabeledContent("Faltam", value: plan.remaining.brl)
                            if let average = report.grossPerHour {
                                Text("Na média dos últimos \(WorkPace.windowDays) dias, \(average.brl)/h, \(plan.hoursAtAverage.br(1)) h, ou \(plan.hoursPerDayAtAverage.br(1)) h por dia nos \(plan.daysLeft) dias que restam.")
                            }
                            if let best = plan.best, let rate = best.grossPerHour,
                               let hours = plan.hoursAtBest, let perDay = plan.hoursPerDayAtBest {
                                Text("Só na faixa de \(best.label), a \(rate.brl)/h, \(hours.br(1)) h, ou \(perDay.br(1)) h por dia.\(plan.fitsInBestBand == false ? " Não cabe na faixa, que tem \(best.width.br(0)) h." : "")")
                                    .bold()
                            }
                        } else if month.gross >= validGoal {
                            Text("Meta do mês batida.").bold()
                        } else {
                            Text("Sem viagens nos últimos \(WorkPace.windowDays) dias para estimar as horas.")
                        }
                    }
                    Picker("Dias", selection: $group) {
                        ForEach(WorkPace.DayGroup.allCases) { g in Text(g.label).tag(g) }
                    }.pickerStyle(.segmented)
                    if let rate = filtered.grossPerHour {
                        LabeledContent("\(group.label), \(filtered.sessions) \(filtered.sessions == 1 ? "sessão" : "sessões")", value: "\(rate.brl)/h em \(filtered.hours.br(1)) h")
                    } else {
                        Text("Sem sessões de \(group.label) na janela.")
                    }
                    ForEach(filtered.bands) { band in
                        if let rate = band.grossPerHour {
                            LabeledContent(band.isSmallSample ? "\(band.label), amostra pequena" : band.label,
                                           value: "\(rate.brl)/h em \(band.hours.br(1)) h")
                                .font(.subheadline)
                                .foregroundStyle(band.isSmallSample ? .secondary : .primary)
                        }
                    }
                    Text("Faixas com as sessões iniciadas de \(report.window.start.formatted(date: .abbreviated, time: .shortened)) até agora (\(WorkPace.windowDays) dias).")
                        .font(.caption)
                }
            }
        } header: {
            Text("Ritmo do mês")
        } footer: {
            Text("R$/h bruto e teto, sem custo da moto. Conta o tempo de cada sessão, da primeira viagem até 15 min depois do início da última, com a espera de até 45 min entre corridas. A espera fora das sessões fica fora. Só viagens de R$ 5 ou mais. O mês segue o dia de trabalho, com a madrugada até 5h no dia anterior, por isso o bruto pode diferir do bruto importado abaixo.")
        }
    }
}

/// Turno do dia lógico de hoje contra o histórico do grupo dele (R$/h e melhor faixa) e o do outro grupo.
private struct DayReference: View {
    let sessions: [WorkPace.Session]
    let now: Date

    private var calendar: Calendar {
        var c = Calendar.current
        c.locale = Locale(identifier: "pt_BR")
        return c
    }

    var body: some View {
        let cal = calendar
        let day = WorkPace.logicalDay(now, calendar: cal)
        let dayName = cal.weekdaySymbols[cal.component(.weekday, from: day) - 1]
        let shift = WorkPace.today(sessions: sessions, now: now, calendar: cal)
        let history = WorkPace.todayReference(sessions: sessions, now: now, calendar: cal)
        let otherGroup: WorkPace.DayGroup = history.group == .monToThu ? .friToSun : .monToThu
        let other = WorkPace.todayReference(sessions: sessions, now: now, calendar: cal, group: otherGroup)
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Turno de \(dayName), \(history.group.label)",
                           value: shift.grossPerHour.map { "\($0.brl)/h" } ?? "sem viagem")
            if shift.hours > 0 {
                Text("\(shift.gross.brl) em \(shift.hours.br(1)) h de sessão neste turno.").font(.caption)
            }
            if let rate = history.grossPerHour {
                LabeledContent("Histórico de \(history.group.label)", value: "\(rate.brl)/h")
                if let best = history.best, let bestRate = best.grossPerHour {
                    LabeledContent("Melhor faixa de \(history.group.label)", value: "\(best.label), \(bestRate.brl)/h")
                        .bold()
                }
                if let otherRate = other.grossPerHour {
                    LabeledContent("Contra \(otherGroup.label)", value: "\(otherRate.brl)/h")
                }
            }
            Text("O turno segue o dia de trabalho, que vira às 5h, então viagens entre 0h e 5h contam no dia anterior, diferente da linha Hoje, desde 0h. Em dia forte vale esticar o turno, em dia fraco vale encerrar cedo. Histórico dos \(WorkPace.windowDays) dias antes deste turno.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MonthSummary: View {
    let samples: [ShiftStats.Sample]
    @AppStorage("remainingWorkDays") private var planned = 0
    @AppStorage("workMonthKey") private var monthKey = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { tick in
            let now = tick.date
            let cal = Calendar.current
            let key = cal.component(.year, from: now) * 100 + cal.component(.month, from: now)
            let month = samples.filter { $0.trip.date <= now && cal.isDate($0.trip.date, equalTo: now, toGranularity: .month) }
            let past = month.filter { !cal.isDate($0.trip.date, inSameDayAs: now) }
            let worked = Set(past.map { cal.startOfDay(for: $0.trip.date) }).count
            let gross = month.reduce(0.0) { $0 + $1.trip.fare }
            let available = max(0, (cal.range(of: .day, in: .month, for: now)?.count ?? 0) - cal.component(.day, from: now))
            let days = monthKey == key ? min(planned, available) : 0
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Bruto importado no mês", value: gross.brl)
                Stepper("Dias a trabalhar após hoje, \(days)", value: Binding(
                    get: { days }, set: { planned = $0; monthKey = key }
                ), in: 0...available)
                if worked > 0 && days > 0 {
                    let mean = past.reduce(0.0) { $0 + $1.trip.fare } / Double(worked)
                    LabeledContent("Projeção bruta", value: (gross + mean * Double(days)).brl)
                    Text("Média de \(worked) dias anteriores com viagens importadas neste mês. Não projeta o restante de hoje. Reveja os dias planejados a cada turno.")
                        .font(.caption)
                }
            }
        }
    }
}
