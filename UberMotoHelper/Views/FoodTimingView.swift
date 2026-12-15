import SwiftUI

enum FoodHistory {
    static let key = "foodTimes.v1"
    static func read(_ data: Data) -> [FoodTiming]? {
        if data.isEmpty { return [] }
        return try? JSONDecoder().decode([FoodTiming].self, from: data)
    }

    static func estimate(_ offer: ParsedOffer) -> String? {
        guard offer.isFoodDelivery, offer.pickupUnknown, offer.tripMin == nil,
              let samples = read(UserDefaults.standard.data(forKey: key) ?? Data()),
              let result = FoodTiming.median(km: offer.tripKm, samples: samples) else { return nil }
        return "Mediana Food \(result.minutes.br(0)) minutos em \(result.count) entregas"
    }
}

struct FoodTimingView: View {
    @AppStorage(FoodHistory.key) private var data = Data()
    @State private var distance: Double?
    @State private var minutes: Double?
    var body: some View {
        Form {
            if let samples = FoodHistory.read(data) {
                Section {
                    TextField("Distância total da oferta em km", value: $distance, format: .number)
                    TextField("Minutos do aceite à entrega", value: $minutes, format: .number)
                    Button("Registrar entrega de agora") {
                        guard let distance, let minutes, distance > 0, minutes > 0,
                              let saved = try? JSONEncoder().encode([FoodTiming(km: distance, minutes: minutes)] + samples)
                        else { return }
                        data = saved
                        self.distance = nil
                        self.minutes = nil
                    }.disabled((distance ?? 0) <= 0 || (minutes ?? 0) <= 0)
                } footer: {
                    Text("Inclua busca e espera. Com cinco entregas nos últimos 30 dias a até 20% da distância, a oferta mostra a mediana. É uma referência separada da cor e do faturamento.")
                }.keyboardType(.decimalPad)
                Section("Medições") {
                    ForEach(samples) { sample in
                        LabeledContent(sample.measuredAt.formatted(date: .numeric, time: .shortened),
                                       value: "\(sample.km.br()) km, \(sample.minutes.br()) min")
                    }.onDelete { offsets in
                        var remaining = samples
                        remaining.remove(atOffsets: offsets)
                        if let saved = try? JSONEncoder().encode(remaining) { data = saved }
                    }
                }
            } else { Text("Falha ao ler medições. Dados preservados.") }
        }.navigationTitle("Tempos da 99 Food")
    }
}
