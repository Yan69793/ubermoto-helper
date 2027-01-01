import MapKit
import SwiftUI

struct RideStop: Hashable, Identifiable {
    enum Kind: String { case currentDestination, nextPickup, nextDestination }
    let kind: Kind
    let address: String
    var id: String { kind.rawValue }

    var title: String {
        switch kind {
        case .currentDestination: return "Destino da atual"
        case .nextPickup: return "Embarque da próxima"
        case .nextDestination: return "Destino da próxima"
        }
    }

    var color: Color {
        switch kind {
        case .currentDestination: return .blue
        case .nextPickup: return .orange
        case .nextDestination: return .green
        }
    }
}

/// As duas corridas num mapa só. Serve para consultar, não guia e não abre outro aplicativo.
/// Alfinete = rua, número e município conferidos. Círculo = só a rua. Sem a rua conferida, nada no mapa.
struct RideMap: View {
    let stops: [RideStop]
    /// Com o alerta de área ligado o mapa abre sozinho e manda à Apple o destino da atual e, da próxima, o embarque e
    /// o destino, mesmo sem "Conferir também o trajeto". Está dito em Ajustes.
    @AppStorage(SettingsKeys.riskAlertEnabled) private var automatic = true
    @State private var asked = false
    @State private var loading = false
    @State private var points: [RideStop: RiskCheckService.MapPoint] = [:]
    @State private var legs: [LegRow] = []
    @State private var location = DriverLocation()
    @State private var camera: MapCameraPosition = .automatic
    @Environment(\.scenePhase) private var scenePhase

    private struct LegRow: Identifiable {
        let id: String
        let title: String
        let leg: RiskCheckService.Leg
        let approximate: Bool

        var value: String {
            let text = "\(leg.km.br()) km, \(Int(leg.minutes.rounded(.up))) min"
            return approximate ? text + ", aproximado" : text
        }
    }

    private struct Request: Hashable {
        let stops: [RideStop]
        let latitude: Double?
        let longitude: Double?
    }

    private struct Node {
        let name: String
        let coordinate: CLLocationCoordinate2D?
        let approximate: Bool
    }

    /// Ponto que pode ir ao mapa sem parecer mais certo do que é.
    private func usable(_ stop: RideStop) -> RiskCheckService.MapPoint? {
        guard let point = points[stop], !point.approximate || point.onStreet else { return nil }
        return point
    }

    private var exact: [RideStop] { stops.filter { usable($0)?.approximate == false } }
    private var streetOnly: [RideStop] { stops.filter { usable($0)?.approximate == true } }
    private var missing: [RideStop] { loading ? [] : stops.filter { usable($0) == nil } }

    var body: some View {
        if automatic || asked {
            VStack(alignment: .leading, spacing: 8) {
                map
                if loading { ProgressView("Localizando…") }
                ForEach(missing) { stop in
                    Text("\(stop.title): endereço sem confirmação no mapa. Vale o texto do cartão.")
                        .font(.subheadline).foregroundStyle(.orange)
                }
                ForEach(legs) { row in
                    LabeledContent(row.title) { Text(row.value).bold() }
                }
                Button("Incluir minha posição", systemImage: "location") { location.request() }
                    .buttonStyle(.bordered).controlSize(.large)
                if let readAt = location.readAt {
                    Text("Sua posição das " + readAt.formatted(date: .omitted, time: .shortened) + ". Some em poucos minutos.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let message = location.message { Text(message).font(.caption).foregroundStyle(.orange) }
                Text("Trajeto de carro da Apple, não é a rota do Uber. Círculo marca só a rua, sem o número.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .task(id: Request(stops: stops, latitude: location.coordinate?.latitude,
                              longitude: location.coordinate?.longitude)) {
                await load()
            }
            .task(id: location.readAt) {
                guard let readAt = location.readAt else { return }
                try? await Task.sleep(for: .seconds(max(1, DriverLocation.lifetime - Date.now.timeIntervalSince(readAt))))
                guard !Task.isCancelled else { return }
                location.clear()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { location.clear() }
            }
        } else {
            Button("Ver corridas no mapa da Apple", systemImage: "map") { asked = true }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    private var map: some View {
        Map(position: $camera) {
            ForEach(exact) { stop in
                if let point = points[stop] {
                    Marker(stop.title, coordinate: point.coordinate).tint(stop.color)
                }
            }
            ForEach(streetOnly) { stop in
                if let point = points[stop] {
                    MapCircle(center: point.coordinate, radius: 200)
                        .foregroundStyle(stop.color.opacity(0.3))
                    Annotation(stop.title + ", aproximado", coordinate: point.coordinate) {
                        Image(systemName: "questionmark.circle.fill").foregroundStyle(stop.color)
                    }
                }
            }
            ForEach(legs) { row in
                MapPolyline(coordinates: row.leg.path).stroke(.purple, lineWidth: 4)
            }
            if let me = location.coordinate {
                Annotation("Você", coordinate: me) {
                    Image(systemName: "location.circle.fill").font(.title2).foregroundStyle(.blue)
                }
            }
        }
        .frame(height: 300)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func load() async {
        loading = true
        legs = []
        points = points.filter { stops.contains($0.key) }
        for stop in stops where points[stop] == nil {
            let found = await WazeLauncher.answer(within: WazeLauncher.lookupDeadline) {
                await RiskCheckService.shared.coordinate(for: stop.address)
            }
            guard !Task.isCancelled else { return }
            points[stop] = found
        }
        loading = false
        camera = .automatic

        // Trechos só entre pontos seguidos e localizados. Um ponto perdido não pode virar atalho falso.
        var chain: [Node] = []
        if let me = location.coordinate { chain.append(Node(name: "Você", coordinate: me, approximate: false)) }
        for stop in stops {
            let point = usable(stop)
            chain.append(Node(name: stop.title, coordinate: point?.coordinate, approximate: point?.approximate ?? true))
        }
        for (a, b) in zip(chain, chain.dropFirst()) {
            guard let from = a.coordinate, let to = b.coordinate else { continue }
            let leg = await WazeLauncher.answer(within: WazeLauncher.lookupDeadline) {
                await RiskCheckService.shared.leg(from: from, to: to)
            }
            guard !Task.isCancelled else { return }
            if let leg {
                legs.append(LegRow(id: a.name + ">" + b.name, title: a.name + " até " + b.name, leg: leg,
                                   approximate: a.approximate || b.approximate))
            }
        }
    }
}
