import SwiftUI

/// Limites do motorista. Nada aqui recusa corrida: só muda a cor do aviso e escreve o motivo.
struct LimitsView: View {
    @AppStorage(SettingsKeys.maxPickupKm) private var pickupKm = 0.0
    @AppStorage(SettingsKeys.maxPickupMinutes) private var pickupMinutes = 0.0
    @AppStorage(SettingsKeys.minFare) private var fare = 0.0
    @AppStorage(SettingsKeys.minPerKm) private var perKm = 0.0
    @AppStorage(SettingsKeys.minPassengerRating) private var rating = 0.0

    var body: some View {
        Form {
            Section {
                Stepper(value: $pickupKm, in: 0...15, step: 0.5) {
                    LabeledContent("Busca máxima", value: pickupKm > 0 ? pickupKm.br() + " km" : "Desligado")
                }
                Stepper(value: $pickupMinutes, in: 0...40, step: 1) {
                    LabeledContent("Tempo máximo de busca", value: pickupMinutes > 0 ? pickupMinutes.br(0) + " min" : "Desligado")
                }
                Stepper(value: $fare, in: 0...50, step: 0.5) {
                    LabeledContent("Tarifa mínima", value: fare > 0 ? fare.brl : "Desligado")
                }
                Stepper(value: $perKm, in: 0...5, step: 0.05) {
                    LabeledContent("Mínimo por km", value: perKm > 0.001 ? perKm.brl : "Desligado")
                }
            } header: {
                Text("Deixam a oferta vermelha")
            } footer: {
                Text("Basta uma destas para a oferta aparecer como NÃO VALE, sem som. O mínimo por km conta a busca e a viagem. O alerta de área mapeada continua.")
            }
            Section {
                Toggle("Nota mínima do passageiro", isOn: Binding(get: { rating > 0 }, set: { rating = $0 ? 4.7 : 0 }))
                if rating > 0 {
                    Stepper(value: $rating, in: 3...5, step: 0.05) { LabeledContent("Nota", value: rating.br(2)) }
                }
            } header: {
                Text("Tiram o verde")
            } footer: {
                Text("Nota abaixo do mínimo deixa a oferta no máximo amarela. Se a nota não for lida, nada muda. Ela só existe no texto lido da oferta, que é apagado no prazo de Privacidade.")
            }
            BairroList(title: "Bairros a evitar", key: SettingsKeys.avoidedBairros,
                       note: "Destino nesses bairros fica no máximo amarelo. Vale quando o bairro aparece no endereço da oferta.")
            BairroList(title: "Bairros preferidos", key: SettingsKeys.preferredBairros,
                       note: "O aviso diz que o destino é preferido. A cor não muda.")
        }
        .navigationTitle("Seus limites")
    }
}

private struct BairroList: View {
    let title: String
    let key: String
    let note: String
    @State private var names: [String]
    @State private var typed = ""
    @State private var error: String?

    init(title: String, key: String, note: String) {
        self.title = title
        self.key = key
        self.note = note
        _names = State(initialValue: UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    var body: some View {
        Section {
            ForEach(names, id: \.self) { Text($0) }
                .onDelete { offsets in
                    names.remove(atOffsets: offsets)
                    UserDefaults.standard.set(names, forKey: key)
                }
            HStack {
                TextField("Nome do bairro", text: $typed).autocorrectionDisabled()
                Button("Incluir", action: add).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        } header: {
            Text(title)
        } footer: {
            Text(note)
        }
    }

    /// Só bairro da lista da Prefeitura, para erro de digitação não virar filtro que nunca dispara.
    private func add() {
        guard let name = DriverLimits.officialBairro(typed) else {
            error = "Nenhum bairro do Rio com esse nome."
            return
        }
        error = nil
        typed = ""
        guard !names.contains(name) else { return }
        names.append(name)
        UserDefaults.standard.set(names, forKey: key)
    }
}
