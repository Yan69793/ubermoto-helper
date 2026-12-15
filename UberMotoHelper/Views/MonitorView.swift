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
                    DestinationBoard()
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

/// Só os IDs ficam nas preferências. Nenhuma seleção confirma uma corrida na plataforma.
struct DestinationQueue: Codable, Equatable {
    static let key = "pinnedTripIDs"

    static func pin(_ id: UUID, next: Bool, defaults: UserDefaults = .standard) {
        let saved = defaults.data(forKey: key) ?? Data()
        var queue = (try? JSONDecoder().decode(Self.self, from: saved)) ?? Self()
        queue.assign(id, asNext: next)
        if let data = try? JSONEncoder().encode(queue) { defaults.set(data, forKey: key) }
    }

    var current: UUID?
    var next: UUID?

    mutating func assign(_ id: UUID, asNext: Bool) {
        if asNext {
            if current == id { current = nil }
            next = id
        } else {
            if next == id { next = nil }
            current = id
        }
    }

    mutating func advance() {
        current = next
        next = nil
    }

    static func lifetime(hours: Double) -> TimeInterval {
        let limit = SettingsKeys.pinnedDestinationMaxHours
        return (hours > 0 ? min(limit, hours) : limit) * 3_600
    }
}

private struct DestinationBoard: View {
    @AppStorage(DestinationQueue.key) private var saved = Data()
    @AppStorage("destinationDismissedAt") private var dismissed = 0.0
    @AppStorage(SettingsKeys.addressRetentionHours) private var hours = 24.0
    @Query private var records: [OfferRecord]

    init() {
        let cutoff = Date.now.addingTimeInterval(-SettingsKeys.pinnedDestinationMaxHours * 3_600)
        _records = Query(filter: #Predicate<OfferRecord> { $0.date > cutoff },
                         sort: \OfferRecord.date, order: .reverse)
    }

    private var queue: DestinationQueue {
        (try? JSONDecoder().decode(DestinationQueue.self, from: saved)) ?? DestinationQueue()
    }

    private func edit(_ update: (inout DestinationQueue) -> Void) {
        var copy = queue
        update(&copy)
        if let data = try? JSONEncoder().encode(copy) { saved = data }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { _ in
            let now = Date.now
            let recent = records.filter {
                let age = now.timeIntervalSince($0.date)
                return age >= 0 && age < DestinationQueue.lifetime(hours: hours)
            }
            let current = recent.first { $0.uid != nil && $0.uid == queue.current }
            let next = recent.first { $0.uid != nil && $0.uid == queue.next }
            VStack(spacing: 12) {
                if let current {
                    card(current, title: "Corrida atual") {
                        Button("Desafixar atual") { edit { $0.current = nil } }
                    }
                }
                if let next {
                    card(next, title: "Próxima corrida") {
                        Button("Tornar atual") { edit { $0.advance() } }
                        Button("Desafixar próxima") { edit { $0.next = nil } }
                    }
                }
                if let last = recent.first, last.date.timeIntervalSince1970 > dismissed,
                   last.uid == nil || (last.uid != current?.uid && last.uid != next?.uid) {
                    card(last, title: "Última oferta lida, aceite desconhecido") {
                        pinButtons(last)
                        Button("Ocultar") { dismissed = last.date.timeIntervalSince1970 }
                    }
                }
                if !recent.isEmpty {
                    DisclosureGroup("Escolher entre ofertas recentes") {
                        Text("Fixar substitui a seleção daquele espaço. O app não identifica nem aceita corridas. Confira o endereço lido. Também dá para fixar pela notificação expandida. O cartão fica disponível por até três horas.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(recent) { item in
                            VStack(alignment: .leading) {
                                Text(item.date, style: .time).font(.caption)
                                Text(item.destinationAddress ?? "Destino não lido").bold()
                                if let pickup = item.pickupAddress { Text("Busca em \(pickup)").font(.caption) }
                                HStack { pinButtons(item) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                            Divider()
                        }
                    }
                }
            }
            .privacySensitive()
        }
    }

    @ViewBuilder private func pinButtons(_ record: OfferRecord) -> some View {
        if let id = record.uid, record.destinationAddress != nil {
            Button("Fixar atual") { edit { $0.assign(id, asNext: false) } }
            Button("Fixar próxima") { edit { $0.assign(id, asNext: true) } }
        }
    }

    private func card<Actions: View>(_ record: OfferRecord, title: String,
                                     @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).bold()
                Spacer()
                Text(record.date, style: .time)
            }.font(.caption)
            Text(record.destinationAddress ?? "Destino não lido nesta oferta")
                .font(.title3.bold()).textSelection(.enabled)
            if let pickup = record.pickupAddress { Text("Busca em \(pickup)").font(.caption) }
            HStack { actions() }.buttonStyle(.bordered).font(.subheadline)
            DestinationActions(record: record)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
        .id(record.persistentModelID)
    }
}

private struct DestinationActions: View {
    let record: OfferRecord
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
                            Text("Região aproximada. Endereço não confirmado. Confira a busca no Waze.")
                                .foregroundStyle(.orange).font(.caption)
                        }
                        Map(initialPosition: .region(MKCoordinateRegion(center: center,
                            latitudinalMeters: radius, longitudinalMeters: radius))) {
                            if !point.approximate { Marker("Destino", coordinate: center) }
                        }
                        .frame(height: 240)
                    } else {
                        Text("Sem localização confirmada. Tente a busca no Waze.").font(.caption)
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
        wazeButtons(for: record)
            .onDisappear {
                launch?.cancel()
                launch = nil
                wazeBusy = false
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
