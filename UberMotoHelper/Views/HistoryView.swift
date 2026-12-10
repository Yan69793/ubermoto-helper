import SwiftData
import SwiftUI

struct HistoryView: View {
    @Query(sort: \OfferRecord.date, order: .reverse) private var allRecords: [OfferRecord]
    @Environment(\.modelContext) private var context
    /// Padrão "Aceitas": o resumo é das corridas feitas, não de tudo que passou pela tela.
    @AppStorage("historyShowAll") private var showAll = false

    private var records: [OfferRecord] { showAll ? allRecords : allRecords.filter(\.isAccepted) }

    var body: some View {
        NavigationStack {
            List {
                Picker("Mostrar", selection: $showAll) {
                    Text("Aceitas").tag(false)
                    Text("Todas as ofertas").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)

                if !records.isEmpty { summary }
                ForEach(records) { record in
                    NavigationLink { detail(record) } label: { row(record) }
                        .swipeActions(edge: .leading) {
                            Button(record.isAccepted ? "Desmarcar" : "Aceitei",
                                   systemImage: record.isAccepted ? "xmark.circle" : "checkmark.circle") {
                                record.accepted = record.isAccepted ? nil : true
                                try? context.save()
                            }
                            .tint(record.isAccepted ? .gray : .green)
                        }
                }
                .onDelete { offsets in offsets.map { records[$0] }.forEach(context.delete) }
            }
            .overlay {
                if records.isEmpty {
                    if showAll {
                        ContentUnavailableView("Histórico vazio", systemImage: "clock",
                                               description: Text("As ofertas analisadas aparecem aqui."))
                    } else {
                        ContentUnavailableView("Nenhuma corrida aceita", systemImage: "checkmark.circle",
                                               description: Text("Toque em \"Aceitei\" na notificação ou no cartão. Em \"Todas as ofertas\", arraste uma oferta para a direita para marcar."))
                    }
                }
            }
            .navigationTitle("Histórico")
            .toolbar {
                if !allRecords.isEmpty {
                    ShareLink(item: HistoryExportFile(rows: HistoryExport.rows(from: allRecords)),
                              preview: SharePreview("Histórico sem endereços")) {
                        Label("Exportar", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }

    private var summary: some View {
        let s = OfferRecord.summary(of: records)
        return Section(showAll ? "Resumo de todas as ofertas" : "Resumo das corridas aceitas") {
            LabeledContent(showAll ? "Ofertas" : "Corridas", value: "\(s.count)")
            if showAll {
                LabeledContent("Aceitas", value: "\(allRecords.filter(\.isAccepted).count)")
                let right = records.filter { $0.readingLabel == OfferRecord.readingRight }.count
                let wrong = records.filter { $0.readingLabel == OfferRecord.readingWrong }.count
                if right + wrong > 0 { LabeledContent("Leituras conferidas", value: "\(right) certas, \(wrong) erradas") }
            } else {
                LabeledContent("Ganho bruto", value: s.totalFare.brl)
                LabeledContent("Lucro estimado", value: s.totalProfit.brl)
            }
            let alerts = records.filter(\.hasRiskAlert).count
            if alerts > 0 { LabeledContent("Com alerta de área de risco", value: "\(alerts)") }
            LabeledContent("Verdes", value: "\(Int((s.greenShare * 100).rounded()))%")
            LabeledContent("Custo médio até o passageiro", value: s.avgPickupCost.brl)
            LabeledContent("R$/km total médio", value: s.avgRevenuePerKm.brl)
        }
    }

    private func row(_ r: OfferRecord) -> some View {
        HStack {
            if r.isAccepted {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
            }
            if r.hasRiskAlert {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption)
                    .foregroundStyle(r.riskSeverity == 2 ? .red : .orange)
            }
            Circle().fill(r.verdict.color).frame(width: 10, height: 10)
            VStack(alignment: .leading) {
                Text("\(r.fare.brl) · \(r.revenuePerKm.brl)/km").font(.body.weight(.semibold)).monospacedDigit()
                Text(r.pickupUnknown == true
                     ? "Distância total \(r.tripKm.br()) km · busca não informada"
                     : "Busca \(r.pickupKm.br()) km (\(r.pickupCost.brl)) · viagem \(r.tripKm.br()) km")
                    .font(.caption).foregroundStyle(.secondary)
                if let destination = r.destinationAddress {
                    Label(destination, systemImage: "flag.checkered").font(.caption).lineLimit(1)
                }
            }
            Spacer()
            Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func detail(_ r: OfferRecord) -> some View {
        List {
            if r.destinationAddress != nil || r.pickupAddress != nil {
                Section("Endereços") {
                    LabeledContent("Destino", value: r.destinationAddress ?? "não lido")
                    LabeledContent("Busca", value: r.pickupAddress ?? "não lido")
                }
            }
            if r.destinationRiskText != nil || r.routeRiskText != nil {
                Section("Área de risco") {
                    if let text = r.destinationRiskText { LabeledContent("Destino", value: text) }
                    if let text = r.routeRiskText { LabeledContent("Trajeto de carro", value: text) }
                }
            }
            Section("Cálculo") {
                LabeledContent("Tarifa", value: r.fare.brl)
                LabeledContent("Custo até o passageiro",
                               value: r.pickupUnknown == true ? "não informado" : r.pickupCost.brl)
                LabeledContent("R$/km total", value: r.revenuePerKm.brl)
                LabeledContent("Lucro estimado", value: r.profit.brl)
                LabeledContent("R$/hora", value: r.grossPerHour?.brl ?? "sem tempo")
                LabeledContent("Custo/km usado", value: r.costPerKm.brl)
            }
            Section {
                Picker("Leitura", selection: Binding(
                    get: { r.readingLabel ?? "" },
                    set: { r.readingLabel = $0.isEmpty ? nil : $0; try? context.save() }
                )) {
                    Text("Não conferida").tag("")
                    Text("Certa").tag(OfferRecord.readingRight)
                    Text("Errada").tag(OfferRecord.readingWrong)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("A leitura bateu com a tela?")
            } footer: {
                Text("Compare tarifa e distâncias com o que você viu no Uber ou na 99. Serve para medir os erros de leitura.")
            }
            Section("Texto lido") {
                Text(r.rawText).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .navigationTitle(r.verdict.label)
    }
}
