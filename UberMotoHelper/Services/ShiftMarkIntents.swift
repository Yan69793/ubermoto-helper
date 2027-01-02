import AppIntents
import Foundation

/// "Iniciar turno" e "Encerrar turno" do app Atalhos, para marcar pelo relógio ou por um botão.
/// Só em segundo plano, pelo mesmo motivo do `ReadingCheckIntent`: abrir o UberMoto tiraria o mapa da frente.
/// Encerrar por aqui não desliga a captura, que só se desliga no app.
struct StartShiftIntent: AppIntent {
    static let title: LocalizedStringResource = "Iniciar turno"
    static let description: IntentDescription? = IntentDescription(
        "Marca o início do turno no UberMoto e avisa se a leitura das ofertas estiver desligada. Não liga a captura.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = ShiftMarkStore.start()
        await ReadingCheck.shared.run { await NotificationService.shared.notifyReadingOff() }
        return .result(dialog: "\(outcome.text)")
    }
}

struct EndShiftIntent: AppIntent {
    static let title: LocalizedStringResource = "Encerrar turno"
    static let description: IntentDescription? = IntentDescription(
        "Marca o fim do turno em andamento no UberMoto. Não desliga a captura.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(ShiftMarkStore.end().text)")
    }
}

/// Grava no mesmo lugar da tela "Meu turno".
@MainActor
enum ShiftMarkStore {
    static func start(_ defaults: UserDefaults = .standard, now: Date = .now) -> ShiftMark.Outcome {
        save(ShiftMark.start(defaults.data(forKey: FullExport.shiftsKey) ?? Data(), now: now,
                             costPerKm: cost(defaults)), in: defaults)
    }

    static func end(_ defaults: UserDefaults = .standard, now: Date = .now) -> ShiftMark.Outcome {
        save(ShiftMark.end(defaults.data(forKey: FullExport.shiftsKey) ?? Data(), now: now), in: defaults)
    }

    private static func cost(_ defaults: UserDefaults) -> Double {
        defaults.object(forKey: SettingsKeys.costPerKm) == nil ? CostSettings().costPerKm : defaults.double(forKey: SettingsKeys.costPerKm)
    }

    private static func save(_ r: (data: Data?, outcome: ShiftMark.Outcome), in defaults: UserDefaults) -> ShiftMark.Outcome {
        if let data = r.data { defaults.set(data, forKey: FullExport.shiftsKey) }
        return r.outcome
    }
}
