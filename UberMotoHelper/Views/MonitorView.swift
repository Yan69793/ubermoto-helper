import MapKit
import SwiftData
import SwiftUI

struct MonitorView: View {
    @Environment(MonitorController.self) private var monitor
    @State private var manualText = ""
    @State private var manualFailed = false
    @State private var showOCR = false
    @State private var diagnosticLines: [String] = []
    @State private var missedNoted = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let problem = monitor.notificationProblem { notificationWarning(problem) }
                    RideBoard()
                    statusLine

                    if let analysis = monitor.lastAnalysis {
                        AnalysisCard(analysis: analysis, date: monitor.lastAnalysisDate,
                                     risk: monitor.lastRisk, riskUnverified: monitor.lastRiskUnverified,
                                     route: monitor.routeStatus,
                                     returnTrip: monitor.returnStatus)
                    } else {
                        ContentUnavailableView("Nenhuma oferta ainda",
                                               systemImage: "text.viewfinder",
                                               description: Text("Inicie o monitoramento e abra o Uber, a 99 ou a Lalamove."))
                    }
                    if !monitor.lalamoveCards.isEmpty { lalamoveList }

                    missedOffer
                    manualTest
                    if !monitor.lastOCRText.isEmpty { ocrDebug }
                    captureDiagnostics
                }
                .padding()
            }
            // O processador ignora frames com este texto: impede o app de analisar a própria tela.
            .navigationTitle("UberMoto Helper")
            // Sempre à mão: com duas corridas guardadas, o botão ficava abaixo dos cartões e do mapa.
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if monitor.canSilenceStoppedNotices { silenceButton }
                    startButton
                }
                .padding(.horizontal).padding(.vertical, 8).background(.bar)
            }
        }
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

    /// Captura caída: encerra de vez, sem religar no desbloqueio nem repetir "Captura parou".
    private var silenceButton: some View {
        Button {
            monitor.stop()
        } label: {
            Label("Encerrar e calar os avisos", systemImage: "bell.slash")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
    }

    private func notificationWarning(_ problem: NotificationProblem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(problem.message, systemImage: "bell.slash.fill").font(.headline)
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                Link("Abrir Ajustes do iPhone", destination: url).buttonStyle(.bordered).controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.red, lineWidth: 2))
    }

    /// A lista não traz o km da entrega: mostra o custo de chegar à coleta e até que distância o pedido ainda vale.
    private var lalamoveList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Lista da Lalamove").font(.headline)
            ForEach(Array(monitor.lalamoveCards.enumerated()), id: \.offset) { _, card in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        if let from = card.pickupBairro, let to = card.destinationBairro {
                            Text("\(from) até \(to)").font(.subheadline.weight(.semibold))
                        } else {
                            Text("Bairros não lidos").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(card.fare.brl).monospacedDigit()
                    }
                    lalamoveHint(card.hint(settings: SettingsStore.current())).font(.subheadline.weight(.semibold))
                    Text("Custo até a coleta, cerca de \(card.pickupCost(perKm: SettingsStore.current().costPerKm).brl) (aprox. \(card.pickupKm.br()) km)")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Text("A lista não mostra a distância da entrega. Abra o pedido na Lalamove para a conta completa.")
                .font(.caption).foregroundStyle(.secondary)
            if let at = monitor.lalamoveCardsAt {
                Text(at.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
    }

    private func lalamoveHint(_ hint: LalamoveParser.Card.Hint) -> Text {
        switch hint {
        case .upTo(let km): return Text("Vale se a entrega tiver até \(km.br()) km")
        case .borderline: return Text("No limite, só com entrega bem curta")
        case .tooFar: return Text("Não vale, a coleta é longe demais").foregroundColor(.red)
        case .overLimit: return Text("Não vale, fora dos seus limites").foregroundColor(.red)
        }
    }

    /// Fora do diagnóstico recolhido: lá ninguém achava, e o contador ficou em zero por seis dias.
    private var missedOffer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button("Perdi uma oferta", systemImage: "exclamationmark.bubble") {
                monitor.reportMissedOffer()
                missedNoted = true
                refreshDiagnostics()
            }
            .buttonStyle(.bordered).controlSize(.large)
            Text(missedNoted ? "Anotado." : "Use parado, quando uma oferta apareceu no Uber ou na 99 e não chegou aviso.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var statusLine: some View {
        switch monitor.state {
        case .idle:
            if let at = monitor.endedBySystemAt {
                let when = at.formatted(date: Calendar.current.isDateInToday(at) ? .omitted : .abbreviated, time: .shortened)
                Text("Captura encerrada (\(when)) pela tela bloqueada ou pelo controle do iPhone. Toque em Iniciar e escolha a tela de novo.")
                    .foregroundStyle(.red)
            } else {
                Text("Parado").foregroundStyle(.secondary)
            }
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
                Button("Atualizar", systemImage: "arrow.clockwise") { refreshDiagnostics() }
                    .buttonStyle(.bordered)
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

/// Mapa e Waze de uma oferta que ainda não foi guardada.
struct DestinationActions: View {
    let record: OfferRecord
    @AppStorage(SettingsKeys.showWaze) private var showWaze = false
    @State private var wazeNote: String?
    @State private var wazeBusy = false
    @State private var launch: Task<Void, Never>?
    @State private var showMap = false
    @State private var point: RiskCheckService.MapPoint?
    @State private var loading = false

    var body: some View {
        if let destination = record.destinationAddress {
            Button(showMap ? "Fechar mapa" : "Ver destino no mapa da Apple") {
                point = nil
                showMap.toggle()
            }
            if showMap {
                VStack {
                    if loading {
                        ProgressView()
                    } else if let point {
                        let center = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
                        let radius = point.approximate ? 2_000.0 : 450.0
                        if point.approximate {
                            Text("Região aproximada. Endereço não confirmado.")
                                .foregroundStyle(.orange).font(.caption)
                        }
                        Map(initialPosition: .region(MKCoordinateRegion(center: center,
                            latitudinalMeters: radius, longitudinalMeters: radius))) {
                            if !point.approximate { Marker("Destino", coordinate: center) }
                        }
                        .frame(height: 240)
                    } else {
                        Text("A Apple não achou este endereço ou está sem rede.").font(.caption)
                    }
                }
                .task(id: destination) {
                    loading = true
                    let result = await WazeLauncher.answer(within: WazeLauncher.lookupDeadline) {
                        await RiskCheckService.shared.coordinate(for: destination)
                    }
                    guard !Task.isCancelled else { return }
                    point = result
                    loading = false
                }
            }
        }
        if showWaze {
            wazeButtons(for: record)
                .onDisappear {
                    launch?.cancel()
                    launch = nil
                    wazeBusy = false
                }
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
            launch = Task {
                defer { wazeBusy = false }
                let outcome = await WazeLauncher.open(address: address)
                guard !Task.isCancelled else { return }
                switch outcome {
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

}
