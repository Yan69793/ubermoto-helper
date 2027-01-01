import SwiftData
import SwiftUI

@main
struct UberMotoHelperApp: App {
    @State private var monitor = MonitorController()

    init() { SettingsStore.register() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(monitor)
        }
        // TripRecord é modelo novo: o SwiftData acrescenta a tabela sem mexer nas ofertas gravadas.
        .modelContainer(for: [OfferRecord.self, TripRecord.self])
    }
}

struct RootView: View {
    @Environment(MonitorController.self) private var monitor
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            Tab("Monitor", systemImage: "scope") { MonitorView() }
            Tab("Meu turno", systemImage: "chart.bar") { ShiftView() }
            Tab("Histórico", systemImage: "clock.arrow.circlepath") { HistoryView() }
            Tab("Ajustes", systemImage: "gearshape") { SettingsView() }
        }
        // Fora de .active o iOS tira o snapshot do alternador de apps. Se ele mostrasse o cartão com R$ e km,
        // o alternador aberto a partir do Uber (app em .background, leitura ligada) viraria oferta falsa.
        // A capa só tem o nome do app, que é marcador de linha própria no parser.
        .overlay {
            if scenePhase != .active {
                ZStack {
                    Color(.systemBackground).ignoresSafeArea()
                    Text("UberMoto Helper").font(.title2.bold()).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            monitor.attach(context)
            monitor.refreshNotificationProblem()
            SigningReminder.schedule()
            monitor.appBecameActive(scenePhase != .background)
        }
        // Pausa o OCR sempre que a tela do app pode estar visível. `.inactive` também conta: alternador de apps,
        // Central de Controle, seletor do sistema e chamada recebida mostram o app por baixo.
        // Só em `.background` (o Uber ou a 99 na frente) a leitura roda.
        .onChange(of: scenePhase) { _, phase in
            monitor.appBecameActive(phase != .background)
            if phase == .active {
                monitor.openedByDriver()
                monitor.refreshNotificationProblem()
            }
        }
    }
}
