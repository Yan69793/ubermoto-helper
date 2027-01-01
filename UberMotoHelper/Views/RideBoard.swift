import SwiftData
import SwiftUI

/// Corrida atual e próxima no topo da tela. Ofertas novas ficam embaixo e nunca ocupam estes cartões.
struct RideBoard: View {
    @Environment(MonitorController.self) private var monitor
    @AppStorage(DestinationQueue.key) private var saved = Data()
    @AppStorage("destinationDismissedAt") private var dismissed = 0.0
    @AppStorage(SettingsKeys.addressRetentionHours) private var hours = 24.0
    @AppStorage(SettingsKeys.showWaze) private var showWaze = false
    @State private var correcting: OfferRecord?
    @Query private var records: [OfferRecord]

    init() {
        let cutoff = Date.now.addingTimeInterval(-DestinationQueue.maxHours * 3_600)
        _records = Query(filter: #Predicate<OfferRecord> { $0.date > cutoff },
                         sort: \OfferRecord.date, order: .reverse)
    }

    private var queue: DestinationQueue {
        (try? JSONDecoder().decode(DestinationQueue.self, from: saved)) ?? DestinationQueue()
    }

    private func edit(_ change: (inout DestinationQueue) -> Void) {
        DestinationQueue.update(.standard, change)
        monitor.queueChanged()
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { _ in
            content(now: .now)
        }
        .privacySensitive()
        .sheet(item: $correcting) { record in
            DestinationEditor(text: address(record) ?? "") { text in
                if let id = record.uid { edit { $0.correctDestination(text, for: id) } }
            }
        }
    }

    private func address(_ record: OfferRecord) -> String? {
        queue.detail(record.uid)?.correctedDestination ?? record.destinationAddress
    }

    private func find(_ id: UUID?, in recent: [OfferRecord]) -> OfferRecord? {
        guard let id else { return nil }
        return recent.first { $0.uid == id }
    }

    @ViewBuilder private func content(now: Date) -> some View {
        let queue = self.queue
        let limit = DestinationQueue.lifetime(hours: hours)
        let recent = records.filter { (0..<limit).contains(now.timeIntervalSince($0.date)) }
        let current = find(queue.current, in: recent)
        let next = find(queue.next, in: recent)
        let previous = find(queue.previous, in: recent)
        let suggested = find(queue.suggestion?.id, in: recent)
        VStack(spacing: 12) {
            phaseLine
            if queue.needsCheck, current != nil, next != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Perdi parte da corrida na tela do Uber e não sei qual das duas é a atual.").font(.subheadline)
                    HStack {
                        Button("A atual está certa") { edit { $0.confirmCurrent() } }
                        Button("Já é a próxima") { edit { $0.confirmNext() } }
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 16))
            }
            if queue.undoWasAutomatic, queue.canUndo {
                HStack {
                    Text("O app mudou a fila pela tela do Uber. Confira.").font(.subheadline)
                    Spacer()
                    Button("Desfazer") { edit { $0.undo() } }.buttonStyle(.bordered).controlSize(.large)
                }
            }
            if let suggested {
                let twin = [current, next].compactMap { $0 }.contains {
                    abs($0.fare - suggested.fare) < 0.005 && abs($0.pickupKm - suggested.pickupKm) <= 0.15
                        && abs($0.tripKm - suggested.tripKm) <= 0.15
                }
                suggestion(suggested, seen: queue.suggestion?.seenOnScreen == true, twin: twin)
            }
            if let current { currentCard(current, detail: queue.detail(current.uid)) }
            if let next { nextCard(next, detail: queue.detail(next.uid)) }
            if current != nil || next != nil {
                RideMap(stops: stops(current: current, next: next))
            }
            if !queue.undoWasAutomatic, queue.canUndo {
                Button("Desfazer última mudança") { edit { $0.undo() } }.buttonStyle(.bordered).controlSize(.large)
            }
            if let previous {
                DisclosureGroup(previousTitle(queue.slots.ending)) {
                    Text(address(previous) ?? "Destino não lido").bold().textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let replaced = find(queue.slots.replaced, in: recent) {
                DisclosureGroup("Corrida trocada por você") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(address(replaced) ?? "Destino não lido").bold().textSelection(.enabled)
                        HStack { pinButtons(replaced) }.buttonStyle(.bordered).controlSize(.large)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let last = recent.first, last.date.timeIntervalSince1970 > dismissed,
               last.uid == nil || ![queue.current, queue.next, queue.previous, queue.slots.replaced, queue.suggestion?.id].contains(last.uid) {
                lastOffer(last)
            }
            if !recent.isEmpty { offerList(recent) }
        }
    }

    private func previousTitle(_ ending: DestinationQueue.Ending?) -> String {
        switch ending {
        case .cancelled: return "Corrida cancelada"
        default: return "Corrida anterior"
        }
    }

    // MARK: Partes

    private var remaining: String? {
        guard let reading = monitor.navigation, let at = monitor.navigationAt else { return nil }
        var parts: [String] = []
        if let minutes = reading.minutes { parts.append("\(Int(minutes)) min") }
        if let km = reading.km { parts.append("\(km.br()) km") }
        guard !parts.isEmpty else { return nil }
        let time = at.formatted(date: .omitted, time: .shortened)
        return "Faltavam " + parts.joined(separator: " e ") + " no painel do Uber às " + time
    }

    private var phaseLine: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(monitor.phase.label).font(.headline)
            if let remaining { Text(remaining).font(.subheadline).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func suggestion(_ record: OfferRecord, seen: Bool, twin: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(seen ? "A tela mostrou um aceite que parece ser desta oferta. Não guardei sozinho, confirme."
                      : "Talvez você tenha aceitado esta oferta. A distância do painel combina com a busca dela.")
                .font(.subheadline)
            if twin {
                Text("Os valores são iguais aos de uma corrida já guardada. Pode ser ela, com a rua mal lida.")
                    .font(.subheadline)
            }
            Text(record.destinationAddress ?? "Destino não lido").font(.title3.bold())
            HStack {
                pinButtons(record)
                Button("Não aceitei") { edit { $0.dismissSuggestion() } }
            }
            .buttonStyle(.bordered).controlSize(.large).font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 16))
    }

    private func currentCard(_ record: OfferRecord, detail: DestinationQueue.Detail?) -> some View {
        card(record, title: "Corrida atual", detail: detail, tint: .blue) {
            Button("Encerrar") { edit { $0.close(.finished) } }
            Menu("Mais") {
                Button("Cancelada") { edit { $0.close(.cancelled) } }
                Button("Corrigir destino") { correcting = record }
                Button("Desafixar atual") { edit { $0.removeCurrent() } }
            }
        }
    }

    private func nextCard(_ record: OfferRecord, detail: DestinationQueue.Detail?) -> some View {
        card(record, title: "Próxima corrida", detail: detail, tint: .green) {
            Button("Tornar atual") { edit { $0.advance() } }
            Menu("Mais") {
                Button("Corrigir destino") { correcting = record }
                Button("Cancelada, tirar da fila") { edit { $0.removeNext() } }
            }
        }
    }

    private func card<Actions: View>(_ record: OfferRecord, title: String, detail: DestinationQueue.Detail?,
                                     tint: Color, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(record.fare.brl).font(.title3.bold()).monospacedDigit()
            }
            Text(address(record) ?? "Destino não lido nesta oferta")
                .font(.title.bold()).textSelection(.enabled)
            if detail?.correctedDestination != nil {
                Text("Destino corrigido por você. Lido na oferta: " + (record.destinationAddress ?? "nada")).font(.caption)
            }
            if let pickup = record.pickupAddress { Label(pickup, systemImage: "figure.wave").font(.body) }
            Text(facts(record, detail)).font(.subheadline).foregroundStyle(.secondary)
            HStack { actions() }.buttonStyle(.bordered).controlSize(.large)
            if showWaze { DestinationActions(record: record) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(tint, lineWidth: 2))
        .id(record.persistentModelID)
    }

    private func facts(_ record: OfferRecord, _ detail: DestinationQueue.Detail?) -> String {
        var parts: [String] = []
        parts.append((record.pickupUnknown == true ? "Total " : "Viagem ") + record.tripKm.br() + " km")
        if let minutes = record.tripMin { parts.append("\(Int(minutes)) min") }
        if let accepted = detail?.acceptedAt {
            parts.append("aceite lido na tela às " + accepted.formatted(date: .omitted, time: .shortened))
        } else {
            parts.append("oferta lida às " + record.date.formatted(date: .omitted, time: .shortened))
        }
        return parts.joined(separator: ", ")
    }

    private func lastOffer(_ record: OfferRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Última oferta lida, aceite desconhecido").bold()
                Spacer()
                Text(record.date, style: .time)
            }
            .font(.caption)
            Text(record.destinationAddress ?? "Destino não lido nesta oferta").font(.title3.bold()).textSelection(.enabled)
            if let pickup = record.pickupAddress { Text("Busca em \(pickup)").font(.caption) }
            HStack {
                pinButtons(record)
                Button("Ocultar") { dismissed = record.date.timeIntervalSince1970 }
            }
            .buttonStyle(.bordered).controlSize(.large).font(.subheadline)
            DestinationActions(record: record)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        .id(record.persistentModelID)
    }

    private func offerList(_ recent: [OfferRecord]) -> some View {
        DisclosureGroup("Escolher entre ofertas recentes") {
            Text("Fixar troca a corrida daquele espaço, e dá para desfazer. Também dá para fixar pela notificação expandida. O app nunca aceita corrida. Os cartões ficam por até três horas.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(recent) { item in
                VStack(alignment: .leading) {
                    Text(item.date, style: .time).font(.caption)
                    Text(item.destinationAddress ?? "Destino não lido").bold()
                    if let pickup = item.pickupAddress { Text("Busca em \(pickup)").font(.caption) }
                    HStack { pinButtons(item) }.buttonStyle(.bordered).controlSize(.large)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                Divider()
            }
        }
    }

    @ViewBuilder private func pinButtons(_ record: OfferRecord) -> some View {
        if let id = record.uid, record.destinationAddress != nil {
            Button("Fixar atual") { edit { $0.assign(id, asNext: false, readAt: record.date) } }
            Button("Fixar próxima") { edit { $0.assign(id, asNext: true, readAt: record.date) } }
        }
    }

    private func stops(current: OfferRecord?, next: OfferRecord?) -> [RideStop] {
        var out: [RideStop] = []
        if let current, let text = address(current) { out.append(RideStop(kind: .currentDestination, address: text)) }
        if let next, let text = next.pickupAddress { out.append(RideStop(kind: .nextPickup, address: text)) }
        if let next, let text = address(next) { out.append(RideStop(kind: .nextDestination, address: text)) }
        return out
    }
}

private struct DestinationEditor: View {
    @State var text: String
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Rua, número, bairro, município", text: $text, axis: .vertical).autocorrectionDisabled()
                Text("Use com a moto parada. Deixe vazio para voltar ao destino lido na oferta.").font(.footnote)
            }
            .navigationTitle("Corrigir destino")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        save(text)
                        dismiss()
                    }
                }
            }
        }
    }
}
