import SwiftData
import SwiftUI

/// O que o app aprendeu sozinho. Só mostra: nenhuma cor, aviso ou ajuste muda daqui. Regras em Core/StreetLearning.swift.
struct LearningView: View {
    @Query(sort: \TripRecord.date) private var trips: [TripRecord]
    @Query(sort: \OfferRecord.date) private var offers: [OfferRecord]
    @AppStorage("workShifts.v1") private var saved = Data()
    @State private var week: StreetLearning.Week?
    @State private var trial: StreetLearning.Trial?
    @State private var unreadableDays = 0

    var body: some View {
        List {
            if let week { weekSection(week) }
            if let trial { trialSection(trial) }
            if week == nil { ProgressView() }
        }
        .navigationTitle("Aprendizado")
        .task(id: "\(trips.count)|\(offers.count)|\(saved.hashValue)") { await refresh() }
    }

    private func weekSection(_ w: StreetLearning.Week) -> some View {
        Section {
            LabeledContent("Na rua", value: "\(w.streetHours.br(1)) h")
            LabeledContent("Bruto de \(w.trips) viagens", value: w.gross.brl)
            if let rate = w.grossPerHour { LabeledContent("Bruto por hora na rua", value: "\(rate.brl)/h").bold() }
            if let share = w.readShare {
                LabeledContent("Com a leitura ligada", value: "\(w.readHours.br(1)) h, \((share * 100).br(0))% da rua")
            }
            if w.readAwayHours >= 0.05 { LabeledContent("Leitura ligada fora da rua", value: "\(w.readAwayHours.br(1)) h") }
            if w.streetHours == 0 { Text("Sem viagem importada nem turno marcado nesta semana.") }
            if unreadableDays > 0 { Text("\(unreadableDays) dias de leitura não puderam ser lidos e ficaram fora.").font(.caption) }
        } header: {
            Text("Últimos 7 dias")
        } footer: {
            Text("Rua é o turno marcado mais as sessões de viagens importadas, da primeira até 15 min depois do início da última. Online em casa fica fora. Viagem não importada não aparece aqui.")
        }
    }

    private func trialSection(_ t: StreetLearning.Trial) -> some View {
        Section {
            switch t.verdict {
            case .collecting:
                LabeledContent("Dias de rua medidos", value: "\(t.days)")
                if let next = t.nextCheck { Text(t.comparisons.isEmpty ? "Conferência com \(next) dias." : "Ainda sem prova. Nova conferência com \(next) dias.") }
            case .proposed:
                Label("Vale testar esta régua", systemImage: "lightbulb.fill").font(.headline)
                Text("Em Ajustes, ponha Lucro mínimo/h em \(StreetLearning.candidateProfitPerHour.brl), Mínimo R$/km total em \(StreetLearning.candidatePerKm.brl) e Bruto mínimo/h em \(StreetLearning.candidatePerHour.brl). Em Seus limites, desligue o Mínimo por km. Anote os valores de hoje antes, para poder voltar.")
            case .discarded:
                Text("Descartada. Em \(t.days) dias de rua ela não provou ganho. Fique com a sua régua.")
            case .inUse:
                Text("É a régua que você já usa.")
            }
            ForEach(t.comparisons, id: \.confirmation) { c in
                VStack(alignment: .leading) {
                    Text("Se \((c.confirmation * 100).br(0))% dos aceites viram corrida").font(.subheadline)
                    Text("A sua \(c.current.brl)/h, a testada \(c.candidate.brl)/h. Diferença entre \(c.low.brl) e \(c.high.brl).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Régua em teste escondido")
        } footer: {
            Text("Compara a sua régua de agora com \(StreetLearning.candidateProfitPerHour.brl) de lucro por hora sem mínimo por km, só com ofertas lidas na rua desde 2 de janeiro de 2027. É simulação de valor líquido, com a espera incluída, e supõe as mesmas ofertas nas duas. Só propõe se ganhar nas três hipóteses. Nada muda sozinho.")
        }
    }

    /// Copia os números na tela e calcula fora dela: a simulação não pode travar a lista.
    private func refresh() async {
        let now = Date.now
        let figures = trips.map(\.figure)
        let seen = offers.filter { $0.date >= StreetLearning.trialStart }.map { r in
            StreetLearning.Offer(date: r.date, offer: ParsedOffer(
                fare: r.fare, pickupKm: r.pickupKm, tripKm: r.tripKm, pickupMin: r.pickupMin, tripMin: r.tripMin,
                platformPerKm: r.platformPerKm, pickupUnknown: r.pickupUnknown == true))
        }
        let shifts = (try? JSONDecoder().decode([WorkShift].self, from: saved)) ?? []
        let settings = SettingsStore.current()
        let result = await Task.detached { () -> (StreetLearning.Week, StreetLearning.Trial, Int) in
            let watch = WatchStore.shared.all()
            let sessions = WorkPace.sessions(figures)
            let street = StreetLearning.street(sessions: sessions, shifts: shifts, now: now)
            let wide = StreetLearning.street(sessions: sessions, shifts: shifts, now: now, lead: StreetLearning.lead)
            return (StreetLearning.week(trips: figures, street: street, watch: watch.segments, now: now),
                    StreetLearning.trial(offers: seen, street: wide, watch: watch.segments, current: settings,
                                         now: now, calendar: .current),
                    watch.unreadable)
        }.value
        guard !Task.isCancelled else { return }
        (week, trial, unreadableDays) = result
    }
}
