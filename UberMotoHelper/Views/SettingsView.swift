import SwiftUI

struct SettingsView: View {
    @AppStorage(SettingsKeys.costPerKm) private var costPerKm = 0.40
    @AppStorage(SettingsKeys.minRevenuePerKm) private var minRevenuePerKm = 1.20
    @AppStorage(SettingsKeys.minPerKm) private var minPerKm = 0.0
    @AppStorage(SettingsKeys.minRevenuePerHour) private var minRevenuePerHour = 25.0
    @AppStorage(SettingsKeys.soundEnabled) private var soundEnabled = true
    @AppStorage(SettingsKeys.addressRetentionHours) private var addressRetentionHours = 24.0
    @AppStorage(SettingsKeys.riskAlertEnabled) private var riskAlertEnabled = true
    @AppStorage(SettingsKeys.routeCheckEnabled) private var routeCheckEnabled = true
    @AppStorage(SettingsKeys.homeAddress) private var homeAddress = ""
    @AppStorage(SettingsKeys.ocrContrastBoost) private var ocrContrastBoost = false
    @AppStorage(SettingsKeys.ocrPreferBackground) private var ocrPreferBackground = false
    @State private var ignoredZones = SettingsStore.ignoredZones
    @State private var newIgnoredZone = ""
    @State private var ignoredZoneError: String?

    @AppStorage(SettingsKeys.minProfitPerHour) private var netFloor = 0.0
    @AppStorage("motoDistinctSounds") private var tones = false
    @AppStorage(SettingsKeys.compactMoto) private var compact = true
    @AppStorage(SettingsKeys.decisionFirstNotice) private var decisionFirst = false
    @AppStorage(SettingsKeys.showWaze) private var showWaze = false
    @AppStorage(SettingsKeys.followRide) private var followRide = true
    @AppStorage(SettingsKeys.pinnedNotice) private var pinnedNotice = true
    @Environment(MonitorController.self) private var monitor

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink("Saúde da captura") { CaptureHealthView() }
                    NavigationLink("Custos e revisões da NMAX") { MotoCostsView() }
                    NavigationLink("Seus limites") { LimitsView() }
                    LabeledContent("Assinatura do app até", value: SigningReminder.expiration.map {
                        $0.formatted(date: .abbreviated, time: .shortened)
                    } ?? "não encontrada")
                    // Prova qual versão está no iPhone depois de instalar. Vem do CI, "local" fora dele.
                    LabeledContent("Versão", value: Bundle.main.object(forInfoDictionaryKey: "GitCommit") as? String ?? "?")
                }
                Section("Custo da moto") {
                    Stepper(value: $costPerKm, in: 0.01...10.00, step: 0.01) {
                        LabeledContent("Custo por km", value: costPerKm.brl)
                    }
                }

                Section("Metas") {
                    Stepper(value: $minRevenuePerKm, in: 0.50...5.00, step: 0.05) {
                        LabeledContent("Mínimo R$/km total", value: minRevenuePerKm.brl)
                    }
                    Stepper(value: $minRevenuePerHour, in: 5...150, step: 1) {
                        LabeledContent("Bruto mínimo/h", value: minRevenuePerHour.brl)
                    }
                    Stepper(value: $netFloor, in: 0...200, step: 1) {
                        LabeledContent("Lucro mínimo/h", value: netFloor > 0 ? netFloor.brl : "Desligado")
                    }
                    Text("R$/km total conta o km até o passageiro. Amarelo vai de 80% a 100% da meta.")
                        .font(.caption).foregroundStyle(.secondary)
                    if DriverLimits.goalHasNoEffectOnOffer(goal: minRevenuePerKm, minPerKm: minPerKm) {
                        Label("Esta meta de R$/km só conta para a volta para casa. Na oferta quem decide é o mínimo por km de Seus limites, \(minPerKm.brl), e abaixo dele ela já sai NÃO VALE.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                    }
                }

                Section {
                    TextField("Rua, número, bairro, município", text: $homeAddress, axis: .vertical)
                        .textContentType(.fullStreetAddress)
                        .autocorrectionDisabled()
                } header: {
                    Text("Volta para casa")
                } footer: {
                    Text("Inclua rua, número e município para a confirmação. Com o endereço preenchido, o cartão mostra a oferta contando a volta vazia do destino até aqui, sem aviso separado. O endereço fica só neste iPhone e vai para o serviço de mapas da Apple para calcular a rota. Vazio desliga.")
                }

                Section {
                    Toggle("Acompanhar pela tela do Uber", isOn: $followRide)
                    Toggle("Endereços guardados na Central", isOn: $pinnedNotice)
                        .onChange(of: pinnedNotice) { monitor.queueChanged() }
                    Toggle("Mostrar botões do Waze", isOn: $showWaze)
                } header: {
                    Text("Corridas guardadas")
                } footer: {
                    Text("Acompanhar lê “Encontro com”, “Destino de” e “Viagem encontrada” no Uber. Guarda a corrida só em espaço vazio e passa a próxima para atual quando a viagem termina, sempre com Desfazer. Não aceita nem recusa nada. O aviso da Central é silencioso e mostra o endereço. Para esconder na tela bloqueada, use Pré-visualizações nos Ajustes do iPhone.")
                }

                Section {
                    Toggle("Modo moto, priorizar lucro por hora", isOn: $compact)
                    Toggle("R$/km e bairro do destino no detalhe", isOn: $decisionFirst)
                    Toggle("Som e vibração", isOn: $soundEnabled)
                    Toggle("Tom próprio do app", isOn: $tones).disabled(!soundEnabled)
                    if tones && soundEnabled {
                        Text("Dois tons subindo quando vale. Um tom só quando vale pelo km, mas falta o tempo.").font(.caption)
                    }
                } header: {
                    Text("Aviso")
                } footer: {
                    Text("Toda oferta aparece como VALE, NO LIMITE ou NÃO VALE. Entre as ofertas, só VALE toca som. O alerta de área mapeada e o de captura parada têm som próprio.")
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
                    Toggle("Avisar entrada em área mapeada", isOn: $riskAlertEnabled)
                    Toggle("Conferir também o trajeto", isOn: $routeCheckEnabled)
                        .disabled(!riskAlertEnabled)
                } header: {
                    Text("Áreas mapeadas")
                } footer: {
                    Text("Usa o mapa de favelas do IPP (Limite de Favelas 2022, Data.Rio, licença CC BY 4.0), só do município do Rio. O contorno não mede criminalidade. Proximidade aparece no cartão sem disparar alerta. Para localizar o destino, o texto do endereço vai para o serviço de mapas da Apple. Conferir o trajeto manda também o endereço de busca do passageiro e pede à Apple a rota de carro entre os dois pontos, a moto pode cortar caminho que o carro não corta. Ao desligar, uma checagem já iniciada pode continuar.")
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
                    Text("As ofertas lidas ficam neste iPhone e não aparecem mais no Histórico. As viagens importadas guardam só o bairro, nunca o endereço. Com o alerta de área de risco ligado, o app envia à Apple o endereço de destino. Com “Conferir também o trajeto” ligado, envia de cada oferta também o endereço de busca e consulta a rota. Com o alerta ligado, o mapa das corridas guardadas abre sozinho e envia os destinos, o embarque da próxima e os trechos entre eles, mesmo sem “Conferir também o trajeto”. Com o alerta desligado, isso só acontece quando você abre o mapa. Sua posição só é lida quando você toca em “Incluir minha posição”, vai à Apple para calcular o trecho, some em poucos minutos e não é gravada. O aviso das corridas guardadas deixa o endereço na Central de Notificações até a corrida sair da fila. Se o app estiver fechado quando o prazo vencer, ele sai quando você abrir. Ao tocar em “Busca no Waze” ou “Destino no Waze”, o app envia à Apple o endereço daquele toque, mesmo com o alerta desligado, e o Waze recebe a coordenada ou o texto. Após o prazo, o app tenta remover os endereços quando abre ou volta à tela.")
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
