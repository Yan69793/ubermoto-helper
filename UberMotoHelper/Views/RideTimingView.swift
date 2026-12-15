import SwiftUI

struct RideTimingView: View {
    @State private var samples: [RideTiming] = []

    var body: some View {
        List {
            Section {
                if let factor = RideTiming.factor(samples, at: .now) {
                    LabeledContent("Viagem perto deste horário", value: "\(factor.ratio.br(2)) vez o informado")
                    LabeledContent("Corridas na conta", value: "\(factor.count)")
                } else {
                    Text("Faltam medições. A conta aparece com cinco corridas perto deste horário em 60 dias.")
                }
            } footer: {
                Text("Medido pela tela do Uber, do começo da viagem até perto do fim. Só entra corrida guardada como atual e vista do embarque ao destino. Não muda a cor da oferta.")
            }
            Section("Medições") {
                ForEach(Array(samples.reversed().enumerated()), id: \.offset) { _, item in row(item) }
            }
        }
        .navigationTitle("Tempos medidos")
        .onAppear { samples = RideTiming.load() }
    }

    private func row(_ item: RideTiming) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption)
            Text("Viagem \(item.tripMinutes.br(0)) min, informado \(item.offeredTripMinutes.br(0)) min").bold()
            if let wait = item.waitMinutes {
                Text("Da oferta ao início \(wait.br(0)) min, com busca e espera").font(.subheadline)
            }
            if let offered = item.offeredPickupMinutes {
                Text("Busca informada \(offered.br(0)) min").font(.subheadline)
            }
            if let origin = item.origin, let destination = item.destination {
                Text("\(origin) até \(destination)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
