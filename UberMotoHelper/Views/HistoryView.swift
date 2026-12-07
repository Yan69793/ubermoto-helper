import SwiftData
import SwiftUI

struct HistoryView: View {
    @Query(sort: \OfferRecord.date, order: .reverse) private var records: [OfferRecord]
    @Environment(\.modelContext) private var context

    var body: some View {
        NavigationStack {
            List {
                if !records.isEmpty { summary }
                ForEach(records) { record in
                    NavigationLink { detail(record) } label: { row(record) }
                }
                .onDelete { offsets in offsets.map { records[$0] }.forEach(context.delete) }
            }
            .overlay {
                if records.isEmpty {
                    ContentUnavailableView("Histórico vazio", systemImage: "clock",
                                           description: Text("As ofertas analisadas aparecem aqui."))
                }
            }
            .navigationTitle("Histórico")
        }
    }

    private var summary: some View {
        let total = Double(records.count)
        let green = Double(records.filter { $0.verdict == .green }.count)
        let avgPickupCost = records.map(\.pickupCost).reduce(0, +) / total
        let avgPerKm = records.map(\.revenuePerKm).reduce(0, +) / total
        return Section("Resumo") {
            LabeledContent("Ofertas", value: "\(records.count)")
            LabeledContent("Verdes", value: "\(Int((green / total * 100).rounded()))%")
            LabeledContent("Custo médio até o passageiro", value: avgPickupCost.brl)
            LabeledContent("R$/km total médio", value: avgPerKm.brl)
        }
    }

    private func row(_ r: OfferRecord) -> some View {
        HStack {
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
            Section("Cálculo") {
                LabeledContent("Tarifa", value: r.fare.brl)
                LabeledContent("Custo até o passageiro",
                               value: r.pickupUnknown == true ? "não informado" : r.pickupCost.brl)
                LabeledContent("R$/km total", value: r.revenuePerKm.brl)
                LabeledContent("Lucro estimado", value: r.profit.brl)
                LabeledContent("R$/hora", value: r.grossPerHour?.brl ?? "sem tempo")
                LabeledContent("Custo/km usado", value: r.costPerKm.brl)
            }
            Section("Texto lido") {
                Text(r.rawText).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .navigationTitle(r.verdict.label)
    }
}
