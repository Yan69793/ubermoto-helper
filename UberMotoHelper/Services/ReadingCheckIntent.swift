import AppIntents

/// Ação "Conferir leitura" do app Atalhos, para uma automação "quando o Uber Driver abrir".
/// Só em segundo plano: abrir o UberMoto tiraria o mapa da frente com a moto andando.
/// Sem `AppShortcutsProvider`: há atalhos prontos de apps sumindo no iOS 27.3 (Apple Developer Forums, 862020). A automação usa a
/// ação direto.
struct ReadingCheckIntent: AppIntent {
    static let title: LocalizedStringResource = "Conferir leitura"
    static let description: IntentDescription? = IntentDescription(
        "Avisa se a leitura das ofertas estiver desligada. Não abre o UberMoto nem liga a captura.")
    static let supportedModes: IntentModes = .background

    func perform() async throws -> some IntentResult {
        await ReadingCheck.shared.run { await NotificationService.shared.notifyReadingOff() }
        return .result()
    }
}
