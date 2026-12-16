import PhotosUI
import SwiftData
import SwiftUI

/// Histórico de viagens feitas, importado de prints do Uber Driver (pedido do Yan em 11/12/2026).
/// As ofertas lidas pela captura não aparecem mais aqui.
struct HistoryView: View {
    @Query(sort: \TripRecord.date, order: .reverse) private var trips: [TripRecord]
    @Query private var offers: [OfferRecord]
    @Environment(\.modelContext) private var context

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var working = false
    @State private var progress = ""
    @State private var review: ImportReview?
    @State private var message: String?
    /// Cruzar viagens e ofertas a cada desenho da tela pesaria com meses de uso.
    @State private var coverage: OfferCoverage.Result?
    /// O texto vai pronto: o alerta ainda desenha enquanto some, e ler um registro já apagado derruba o app.
    private struct PendingDelete { let trip: TripRecord; let text: String }
    @State private var deleting: PendingDelete?

    var body: some View {
        NavigationStack {
            List {
                if let message {
                    Section { Text(message).font(.callout) }
                }
                if !trips.isEmpty {
                    summary
                    // Arrastar só abre a pergunta. Antes, um deslize apagava a viagem de vez.
                    ForEach(trips) { trip in
                        row(trip).swipeActions(allowsFullSwipe: false) {
                            Button("Apagar") {
                                deleting = PendingDelete(trip: trip, text: trip.fare.brl + " em "
                                    + trip.date.formatted(date: .abbreviated, time: .shortened) + ". Não dá para desfazer.")
                            }
                            .tint(.red)
                        }
                    }
                }
            }
            .overlay {
                if working {
                    ProgressView(progress).padding().background(.regularMaterial, in: .rect(cornerRadius: 12))
                } else if trips.isEmpty {
                    ContentUnavailableView {
                        Label("Nenhuma viagem importada", systemImage: "photo.on.rectangle")
                    } description: {
                        Text("Toque em Importar e escolha prints do Histórico de ganhos ou de Detalhes da viagem do Uber Driver. Antes de salvar, você confere o que foi lido.")
                    }
                }
            }
            .navigationTitle("Histórico")
            // Pelas datas, e não pela contagem: importar um print pode só corrigir o dia de uma viagem que já existia.
            .task(id: [trips.map(\.date), offers.map(\.date)]) {
                coverage = OfferCoverage.evaluate(trips: trips.map { .init(date: $0.date, fare: $0.fare) },
                                                  offers: offers.map { .init(date: $0.date, fare: $0.fare) })
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink(item: FullExportFile(container: context.container), preview: SharePreview("Histórico do UberMoto")) {
                        Label("Exportar", systemImage: "square.and.arrow.up")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: 50, matching: .images) {
                        Label("Importar", systemImage: "square.and.arrow.down")
                    }
                    .disabled(working)
                }
            }
            .alert("Apagar esta viagem?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                   presenting: deleting) { pending in
                Button("Apagar", role: .destructive) { delete(pending.trip) }
                Button("Cancelar", role: .cancel) {}
            } message: { pending in
                Text(pending.text)
            }
            .onChange(of: pickerItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await importPrints(items) }
            }
            .sheet(item: $review) { r in
                ImportReviewView(review: r) { resolved in
                    let saved = TripRecord.save(resolved, in: context)
                    message = saved.saved
                        ? "\(saved.added) viagens novas, \(saved.updated) já existiam e foram completadas."
                        : "O iPhone não conseguiu gravar. Nenhuma viagem desta importação foi salva. Confira o espaço livre e tente de novo."
                    review = nil
                } onCancel: { review = nil }
            }
        }
    }

    private func delete(_ trip: TripRecord) {
        if !context.saveOrUndo("apagar viagem", { context.delete(trip) }) {
            message = "O iPhone não conseguiu apagar. A viagem continua no histórico."
        }
    }

    private var summary: some View {
        let s = TripParser.summary(trips.map(\.figure), calendar: .current)
        return Section {
            LabeledContent("Viagens", value: "\(s.count) em \(s.days) dia\(s.days == 1 ? "" : "s")")
            LabeledContent("Ganho bruto", value: s.gross.brl)
            if s.surgeTotal > 0 { LabeledContent("Preço dinâmico", value: s.surgeTotal.brl) }
            LabeledContent("Km com passageiro", value: "\(s.kmTotal.br()) km")
            if let perKm = s.revenuePerKm { LabeledContent("R$/km com passageiro", value: perKm.brl) }
            if let perHour = s.grossPerPaidHour { LabeledContent("R$/h com passageiro", value: perHour.brl) }
            if let coverage {
                LabeledContent("Com oferta lida pelo app", value: "\(coverage.matched) de \(coverage.trips)")
            }
            ForEach(TripParser.byDay(trips.map(\.figure), calendar: .current), id: \.start) { day in
                LabeledContent(day.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)),
                               value: "\(day.count) · \(day.gross.brl)")
            }
        } header: {
            Text("Resumo")
        } footer: {
            Text("Km e tempo são só do trecho com passageiro, como o Uber mostra. Busca e espera não entram. “Com oferta lida” conta as viagens, desde o começo do uso, com tarifa parecida lida até 45 min antes. Sem par pode ser oferta que o app não leu, captura desligada ou tarifa final diferente. Exportar gera um arquivo com data, valor e bairro de cada viagem, sem endereço nem nome. Mesmo assim, ele mostra por onde você roda: guarde só em lugar seu.")
        }
    }

    private func row(_ t: TripRecord) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(t.fare.brl).font(.body.weight(.semibold)).monospacedDigit()
                if let surge = t.surge, surge > 0 {
                    Label(surge.brl, systemImage: "bolt.fill").font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Text(t.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                if t.assumedDay {
                    Image(systemName: "calendar.badge.exclamationmark").font(.caption).foregroundStyle(.orange)
                        .accessibilityLabel("Dia escolhido na importação")
                }
            }
            Text(TripText.details(km: t.km, durationSec: t.durationSec, vehicle: t.vehicle))
                .font(.caption).foregroundStyle(.secondary)
            if let route = TripText.route(origin: t.originBairro, destination: t.destinationBairro) {
                Text(route).font(.caption).lineLimit(1)
            }
        }
    }

    /// OCR de cada print no aparelho e revisão antes de gravar.
    private func importPrints(_ items: [PhotosPickerItem]) async {
        working = true
        message = nil
        defer {
            working = false
            pickerItems = []
        }
        var parsed: [ParsedTrip] = []
        var cancelled = 0, unreadable = 0, emptyPrints = 0
        for (index, item) in items.enumerated() {
            progress = "Lendo print \(index + 1) de \(items.count)"
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = TripImportService.uprightImage(from: data) else {
                emptyPrints += 1
                continue
            }
            let result = await TripImportService.read(image)
            parsed += result.trips
            cancelled += result.cancelled
            unreadable += result.unreadable
            if result.trips.isEmpty && result.cancelled == 0 { emptyPrints += 1 }
        }
        review = ImportReview(parsed: parsed, prints: items.count, emptyPrints: emptyPrints,
                              cancelled: cancelled, unreadable: unreadable)
    }
}

/// Resultado da leitura dos prints, antes de gravar.
struct ImportReview: Identifiable {
    let id = UUID()
    let parsed: [ParsedTrip]
    let prints: Int
    let emptyPrints: Int
    let cancelled: Int
    let unreadable: Int
}

/// Conferência antes de salvar. O dia das viagens cujo print não mostrava o cabeçalho é escolhido aqui.
struct ImportReviewView: View {
    let review: ImportReview
    let onSave: ([ResolvedTrip]) -> Void
    let onCancel: () -> Void

    @State private var fallbackDay = Date()
    @State private var removed: Set<String> = []

    private var resolution: (trips: [ResolvedTrip], unresolved: Int) {
        TripParser.resolve(review.parsed, fallbackDay: fallbackDay, reference: .now, calendar: .current)
    }

    private func key(_ r: ResolvedTrip) -> String { TripKey.make(date: r.date, fare: r.trip.fare) }

    var body: some View {
        let resolved = resolution
        let kept = resolved.trips.filter { !removed.contains(key($0)) }
        NavigationStack {
            List {
                Section {
                    Text(report(resolved.unresolved)).font(.callout)
                }
                if review.parsed.contains(where: { $0.day == nil }) {
                    Section {
                        DatePicker("Dia", selection: $fallbackDay, in: ...Date(), displayedComponents: .date)
                    } header: {
                        Text("Viagens sem dia no print")
                    } footer: {
                        Text("A lista do Uber só mostra o dia no começo de cada dia. Viagens marcadas com o calendário laranja usam o dia escolhido aqui.")
                    }
                }
                Section("Viagens lidas") {
                    ForEach(Array(resolved.trips.enumerated()), id: \.offset) { _, r in
                        let isRemoved = removed.contains(key(r))
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(r.trip.fare.brl).font(.body.weight(.semibold)).monospacedDigit()
                                    Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                                    if r.assumedDay {
                                        Image(systemName: "calendar.badge.exclamationmark")
                                            .font(.caption).foregroundStyle(.orange)
                                    }
                                }
                                Text(TripText.details(km: r.trip.km, durationSec: r.trip.durationSec,
                                                      vehicle: r.trip.vehicle))
                                    .font(.caption).foregroundStyle(.secondary)
                                if let route = TripText.route(origin: r.trip.originBairro,
                                                              destination: r.trip.destinationBairro) {
                                    Text(route).font(.caption)
                                }
                            }
                            Spacer()
                            Button(isRemoved ? "Incluir" : "Tirar") {
                                if isRemoved { removed.remove(key(r)) } else { removed.insert(key(r)) }
                            }
                            .buttonStyle(.bordered)
                            .tint(isRemoved ? .accentColor : .red)
                        }
                        .opacity(isRemoved ? 0.4 : 1)
                    }
                }
            }
            // A chave muda com o dia: "Tirar" feito antes de trocar o dia não vale mais.
            .onChange(of: fallbackDay) { _, _ in removed = [] }
            .navigationTitle("Conferir importação")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar \(kept.count)") { onSave(kept) }.disabled(kept.isEmpty)
                }
            }
        }
    }

    private func report(_ unresolved: Int) -> String {
        var parts = ["\(review.prints) print\(review.prints == 1 ? "" : "s") lido\(review.prints == 1 ? "" : "s")."]
        if review.cancelled > 0 { parts.append("\(review.cancelled) cancelada\(review.cancelled == 1 ? "" : "s") ignorada\(review.cancelled == 1 ? "" : "s").") }
        if review.emptyPrints > 0 { parts.append("\(review.emptyPrints) sem viagem reconhecida.") }
        if review.unreadable > 0 { parts.append("\(review.unreadable) viagem\(review.unreadable == 1 ? "" : "s") sem horário legível ficou de fora.") }
        if unresolved > 0 { parts.append("\(unresolved) com dia que não bate com o calendário ficou de fora.") }
        parts.append("Confira tarifa, horário e km com o print antes de salvar.")
        return parts.joined(separator: " ")
    }
}

enum TripText {
    static func details(km: Double?, durationSec: Int?, vehicle: String) -> String {
        var parts: [String] = []
        if let km { parts.append("\(km.br(2)) km") }
        if let durationSec { parts.append(duration(durationSec)) }
        if !vehicle.isEmpty { parts.append(vehicle) }
        return parts.isEmpty ? "sem km e tempo lidos" : parts.joined(separator: " · ")
    }

    static func duration(_ seconds: Int) -> String {
        let h = seconds / 3_600, m = (seconds % 3_600) / 60, s = seconds % 60
        if h > 0 { return "\(h) h \(m) min" }
        return s > 0 ? "\(m) min \(s) s" : "\(m) min"
    }

    static func route(origin: String?, destination: String?) -> String? {
        switch (origin, destination) {
        case let (o?, d?): return "\(o) → \(d)"
        case let (o?, nil): return "De \(o)"
        case let (nil, d?): return "Para \(d)"
        default: return nil
        }
    }
}
