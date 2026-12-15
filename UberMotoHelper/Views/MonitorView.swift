import SwiftData
import SwiftUI

struct MonitorView: View {
    @Environment(MonitorController.self) private var monitor
    @State private var manualText = ""
    @State private var manualFailed = false
    @State private var showOCR = false
    @State private var diagnosticLines: [String] = []
    @State private var missedNoted = false
    @State private var wazeNote: String?
    @State private var wazeBusy = false

    /// Destino da oferta mais recente, lido do histórico: sobrevive ao cartão do Uber sumir e ao app reabrir.
    @Query(OfferRecord.latest) private var latestRecords: [OfferRecord]
    @AppStorage("destinationDismissedAt") private var destinationDismissedAt: Double = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    pinnedDestination
                    startButton
                    statusLine

                    if let analysis = monitor.lastAnalysis {
                        AnalysisCard(analysis: analysis, date: monitor.lastAnalysisDate,
                                     risk: monitor.lastRisk, riskUnverified: monitor.lastRiskUnverified,
                                     route: monitor.routeStatus,
                                     returnTrip: monitor.returnStatus)
                    } else {
                        ContentUnavailableView("Nenhuma oferta ainda",
                                               systemImage: "text.viewfinder",
                                               description: Text("Inicie o monitoramento e abra o Uber ou a 99."))
                    }

                    manualTest
                    if !monitor.lastOCRText.isEmpty { ocrDebug }
                    captureDiagnostics
                }
                .padding()
            }
            // O processador ignora frames com este texto: impede o app de analisar a própria tela.
            .navigationTitle("UberMoto Helper")
        }
    }

    /// O Uber esconde o destino depois do aceite. Aqui ele fica fixado até chegar outra oferta ou o motorista limpar.
    /// Não dá para saber qual oferta foi aceita (falta o texto da tela pós-aceite), então é a mais recente lida.
    /// Sempre a oferta MAIS RECENTE lida. Se o destino dela não foi lido, diz isso, em vez de mostrar o de
    /// uma oferta anterior. Some depois de `pinnedDestinationMaxHours` para oferta velha não parecer atual.
    @ViewBuilder private var pinnedDestination: some View {
        if let record = latestRecords.first,
           record.date.timeIntervalSince1970 > destinationDismissedAt,
           Date.now.timeIntervalSince(record.date) < SettingsKeys.pinnedDestinationMaxHours * 3_600 {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Destino da última oferta lida", systemImage: "mappin.and.ellipse").font(.caption.bold())
                    Spacer()
                    Text(record.date, style: .relative).font(.caption2)
                    Button("Limpar", systemImage: "xmark.circle.fill") {
                        destinationDismissedAt = record.date.timeIntervalSince1970
                    }
                    .labelStyle(.iconOnly)
                }
                .foregroundStyle(.secondary)
                Text(record.destinationAddress ?? "Destino não lido nesta oferta")
                    .font(.title3.bold())
                    .foregroundStyle(record.destinationAddress == nil ? .secondary : .primary)
                    .textSelection(.enabled)
                Text("Pode não ser a corrida que você aceitou, se chegou outra oferta depois.")
                    .font(.caption2).foregroundStyle(.secondary)
                if let pickup = record.pickupAddress {
                    Text("Busca em \(pickup)").font(.caption).foregroundStyle(.secondary)
                }
                wazeButtons(for: record)
                    .onChange(of: record.date) { wazeNote = nil }      // nota da oferta anterior
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    /// O Waze leva um destino por vez, sempre a partir de onde o motorista está: primeiro a busca, depois,
    /// com o passageiro a bordo, o destino. O toque é do motorista, o app não abre nada sozinho.
    @ViewBuilder private func wazeButtons(for record: OfferRecord) -> some View {
        if record.pickupAddress != nil || record.destinationAddress != nil {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    if let pickup = record.pickupAddress {
                        wazeButton("Busca no Waze", systemImage: "figure.wave", address: pickup)
                    }
                    if let destination = record.destinationAddress {
                        wazeButton("Destino no Waze", systemImage: "flag.checkered", address: destination)
                    }
                }
                if wazeBusy { Text("Procurando o endereço…").font(.caption).foregroundStyle(.secondary) }
                if let wazeNote {
                    Text(wazeNote).font(.caption).foregroundStyle(.orange)
                }
                Text("O toque envia o endereço à Apple, para achar a coordenada, e ao Waze. A rota de moto no Waze ainda não foi testada neste app.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func wazeButton(_ title: String, systemImage: String, address: String) -> some View {
        Button {
            wazeNote = nil
            wazeBusy = true
            Task {
                defer { wazeBusy = false }
                switch await WazeLauncher.open(address: address) {
                case .opened: break
                case .openedBySearch:
                    wazeNote = "Waze aberto pela busca por texto. Confira o destino antes de iniciar."
                case .failed:
                    wazeNote = "Não consegui abrir o Waze. Tente de novo com este app na tela e confira se o Waze está instalado."
                }
            }
        } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .disabled(wazeBusy)
    }

    private var startButton: some View {
        Button {
            monitor.toggle()
        } label: {
            Label(monitor.isRunning ? "Parar monitoramento" : "Iniciar monitoramento",
                  systemImage: monitor.isRunning ? "stop.circle.fill" : "play.circle.fill")
                .font(.title3.bold())
                .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.borderedProminent)
        .tint(monitor.isRunning ? .red : .accentColor)
    }

    @ViewBuilder private var statusLine: some View {
        switch monitor.state {
        case .idle: Text("Parado").foregroundStyle(.secondary)
        case .picking: Text("Escolha \"Tela inteira\" no seletor do sistema").foregroundStyle(.secondary)
        case .running: Text("Captura ligada. A leitura pausa enquanto este app está aberto: vá para o Uber ou a 99. Ofertas lidas: \(monitor.offersSeen)")
                .foregroundStyle(.green)
        case .failed(let message): Text(message).foregroundStyle(.red)
        }
    }

    /// Colar o texto de uma oferta (ou digitar) valida parser e cálculo sem depender da captura.
    private var manualTest: some View {
        DisclosureGroup("Testar com texto da oferta") {
            TextEditor(text: $manualText)
                .frame(minHeight: 110)
                .font(.callout.monospaced())
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            Button("Analisar texto") {
                manualFailed = !monitor.analyzeManual(text: manualText)
            }
            .buttonStyle(.bordered)
            if manualFailed {
                Text("Não achei tarifa e as duas distâncias nesse texto.").font(.caption).foregroundStyle(.red)
            }
        }
    }

    /// Telemetria do dia (pesquisa de 10/12/2026). Só contagens, nada de endereço ou valor da oferta.
    private var captureDiagnostics: some View {
        DisclosureGroup("Diagnóstico da captura") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(diagnosticLines, id: \.self) { line in
                    Text(line).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("Perdi uma oferta", systemImage: "exclamationmark.bubble") {
                        monitor.reportMissedOffer()
                        missedNoted = true
                        refreshDiagnostics()
                    }
                    .buttonStyle(.bordered)
                    Button("Atualizar", systemImage: "arrow.clockwise") { refreshDiagnostics() }
                        .buttonStyle(.bordered)
                }
                if missedNoted {
                    Text("Anotado. Use quando uma oferta apareceu no Uber ou na 99 e não chegou aviso.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                ShareLink(item: MetricsExport(), preview: SharePreview("Diagnóstico da captura")) {
                    Label("Exportar diagnóstico", systemImage: "square.and.arrow.up")
                }
            }
            .padding(.top, 6)
        }
        .onAppear { refreshDiagnostics() }
    }

    private func refreshDiagnostics() {
        diagnosticLines = MetricsStore.shared.today().summaryLines
    }

    private var ocrDebug: some View {
        DisclosureGroup("Último texto lido (OCR)", isExpanded: $showOCR) {
            Text(monitor.lastOCRText)
                .font(.caption.monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }
}
