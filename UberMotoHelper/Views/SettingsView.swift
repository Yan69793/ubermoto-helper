import SwiftUI

struct SettingsView: View {
    @AppStorage(SettingsKeys.costPerKm) private var costPerKm = 0.40
    @AppStorage(SettingsKeys.minRevenuePerKm) private var minRevenuePerKm = 1.20
    @AppStorage(SettingsKeys.minRevenuePerHour) private var minRevenuePerHour = 25.0
    @AppStorage(SettingsKeys.soundEnabled) private var soundEnabled = true
    @AppStorage(SettingsKeys.notifyOnlyGreenYellow) private var notifyOnlyGreenYellow = false
    @AppStorage(SettingsKeys.addressRetentionHours) private var addressRetentionHours = 24.0
    @AppStorage(SettingsKeys.riskAlertEnabled) private var riskAlertEnabled = true
    @AppStorage(SettingsKeys.routeCheckEnabled) private var routeCheckEnabled = true
    @AppStorage(SettingsKeys.homeAddress) private var homeAddress = ""
    @AppStorage(SettingsKeys.ocrContrastBoost) private var ocrContrastBoost = false
    @AppStorage(SettingsKeys.ocrPreferBackground) private var ocrPreferBackground = false
    @State private var ignoredZones = SettingsStore.ignoredZones
    @State private var newIgnoredZone = ""
    @State private var ignoredZoneError: String?

    // Calculadora de referência da NMAX, só para sugerir o custo/km.
    @State private var kmPerLiter = 36.5
    @State private var fuelPrice = 6.80
    @State private var maintenancePerKm = 0.20

    private var fuelPerKm: Double { fuelPrice / max(kmPerLiter, 1) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Custo da moto") {
                    Stepper(value: $costPerKm, in: 0.10...1.50, step: 0.01) {
                        LabeledContent("Custo por km", value: costPerKm.brl)
                    }
                }

                Section("Metas") {
                    Stepper(value: $minRevenuePerKm, in: 0.50...5.00, step: 0.05) {
                        LabeledContent("Mínimo R$/km total", value: minRevenuePerKm.brl)
                    }
                    Stepper(value: $minRevenuePerHour, in: 5...150, step: 1) {
                        LabeledContent("Mínimo R$/hora", value: minRevenuePerHour.brl)
                    }
                    Text("R$/km total conta o km até o passageiro. Amarelo vai de 80% a 100% da meta.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    TextField("Rua, número, bairro", text: $homeAddress, axis: .vertical)
                        .textContentType(.fullStreetAddress)
                        .autocorrectionDisabled()
                } header: {
                    Text("Volta para casa")
                } footer: {
                    Text("Com o endereço preenchido, o cartão mostra a oferta contando a volta vazia do destino até aqui. O endereço fica só neste iPhone e vai para o serviço de mapas da Apple para calcular a rota. Vazio desliga.")
                }

                Section("Aviso") {
                    Toggle("Som e vibração", isOn: $soundEnabled)
                    Toggle("Não avisar ofertas vermelhas", isOn: $notifyOnlyGreenYellow)
                }

                Section {
                    Toggle("Reforçar contraste antes de ler", isOn: $ocrContrastBoost)
                    Toggle("Leitura em prioridade baixa", isOn: $ocrPreferBackground)
                } header: {
                    Text("Leitura (teste)")
                } footer: {
                    Text("O contraste 1,2 é aplicado na imagem antes do OCR. A prioridade baixa pede ao iPhone para ler com menos pressa, o que pode atrasar a leitura. Nenhum dos dois foi medido neste app: compare o Diagnóstico com e sem.")
                }

                Section {
                    Toggle("Avisar destino em área de risco", isOn: $riskAlertEnabled)
                    Toggle("Conferir também o trajeto", isOn: $routeCheckEnabled)
                        .disabled(!riskAlertEnabled)
                } header: {
                    Text("Área de risco")
                } footer: {
                    Text("Usa o mapa de favelas do IPP (Limite de Favelas 2022, Data.Rio, licença CC BY 4.0), só do município do Rio. Não mostra qual grupo controla a área. Para localizar o destino, o texto do endereço vai para o serviço de mapas da Apple. Conferir o trajeto manda também o endereço de busca do passageiro e pede à Apple a rota de carro entre os dois pontos, a moto pode cortar caminho que o carro não corta. Ao desligar, uma checagem já iniciada pode continuar.")
                }

                Section {
                    ForEach(ignoredZones, id: \.self) { Text($0) }
                        .onDelete { offsets in
                            ignoredZones.remove(atOffsets: offsets)
                            SettingsStore.ignoredZones = ignoredZones
                        }
                    HStack {
                        TextField("Nome da área", text: $newIgnoredZone).autocorrectionDisabled()
                        Button("Ignorar") { addIgnoredZone() }.disabled(newIgnoredZone.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let ignoredZoneError {
                        Text(ignoredZoneError).font(.caption).foregroundStyle(.red)
                    }
                } header: {
                    Text("Áreas ignoradas")
                } footer: {
                    Text("Áreas do mapa do IPP que você não considera de risco. Elas não geram alerta de destino nem de trajeto. Use o nome como aparece no aviso. Arraste para a esquerda para voltar a avisar.")
                }

                Section {
                    Picker("Guardar endereços por", selection: $addressRetentionHours) {
                        Text("6 horas").tag(6.0)
                        Text("24 horas").tag(24.0)
                        Text("7 dias").tag(168.0)
                        Text("Sempre").tag(0.0)
                    }
                } header: {
                    Text("Privacidade")
                } footer: {
                    Text("As ofertas lidas ficam neste iPhone e não aparecem mais no Histórico. As viagens importadas guardam só o bairro, nunca o endereço. Com o alerta de área de risco ligado, o app envia à Apple o endereço de destino. Só com “Conferir também o trajeto” ligado o app envia também o endereço de busca e consulta a rota. Ao tocar em “Busca no Waze” ou “Destino no Waze”, o app envia à Apple o endereço daquele toque, mesmo com o alerta desligado, e o Waze recebe a coordenada ou o texto. Após o prazo, o app tenta remover os endereços quando abre ou volta à tela.")
                }

                Section("Calcular custo da NMAX") {
                    Stepper(value: $kmPerLiter, in: 20...50, step: 0.5) {
                        LabeledContent("Consumo", value: "\(kmPerLiter.br()) km/l")
                    }
                    Stepper(value: $fuelPrice, in: 4...10, step: 0.05) {
                        LabeledContent("Gasolina", value: fuelPrice.brl)
                    }
                    Stepper(value: $maintenancePerKm, in: 0...0.60, step: 0.01) {
                        LabeledContent("Manutenção e desgaste/km", value: maintenancePerKm.brl)
                    }
                    LabeledContent("Combustível/km", value: fuelPerKm.brl)
                    LabeledContent("Total/km", value: (fuelPerKm + maintenancePerKm).brl)
                    Button("Usar este custo") { costPerKm = ((fuelPerKm + maintenancePerKm) * 100).rounded() / 100 }
                }
            }
            .navigationTitle("Ajustes")
        }
    }

    /// Só aceita nome que existe na base, para um erro de digitação não virar falsa sensação de filtro.
    private func addIgnoredZone() {
        guard let name = RiskZoneIndex.bundled?.zoneName(matching: newIgnoredZone) else {
            ignoredZoneError = "Nenhuma área com esse nome no mapa."
            return
        }
        ignoredZoneError = nil
        newIgnoredZone = ""
        guard !ignoredZones.contains(where: { RiskZoneIndex.zoneKey($0) == RiskZoneIndex.zoneKey(name) }) else { return }
        ignoredZones.append(name)
        SettingsStore.ignoredZones = ignoredZones
    }
}
