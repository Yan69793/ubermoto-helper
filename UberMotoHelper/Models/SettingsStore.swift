import Foundation

/// Configurações em UserDefaults. As views usam @AppStorage com as mesmas chaves;
/// o pipeline de captura lê por aqui, fora da hierarquia de views.
enum SettingsKeys {
    static let costPerKm = "costPerKm"
    static let minRevenuePerKm = "minRevenuePerKm"
    static let minRevenuePerHour = "minRevenuePerHour"
    static let soundEnabled = "soundEnabled"
    static let notifyOnlyGreenYellow = "notifyOnlyGreenYellow"
    static let addressRetentionHours = "addressRetentionHours"
    static let riskAlertEnabled = "riskAlertEnabled"
    static let routeCheckEnabled = "routeCheckEnabled"
    /// O cartão fixado de destino some depois disso, para oferta de ontem não parecer de hoje.
    static let pinnedDestinationMaxHours = 3.0
}

enum SettingsStore {
    static func register() {
        UserDefaults.standard.register(defaults: [
            SettingsKeys.costPerKm: 0.40,
            SettingsKeys.minRevenuePerKm: 1.20,
            SettingsKeys.minRevenuePerHour: 25.0,
            SettingsKeys.soundEnabled: true,
            SettingsKeys.notifyOnlyGreenYellow: false,
            // Endereço é dado do passageiro. Padrão conservador: 24 h. 0 = guardar sempre.
            SettingsKeys.addressRetentionHours: 24.0,
            // Pedido do Yan em 07/12: alerta de área de risco ligado por padrão.
            SettingsKeys.riskAlertEnabled: true,
            // Fase 2 (pedido do Yan em 08/12): checar também o trajeto. Manda o endereço de busca à Apple.
            SettingsKeys.routeCheckEnabled: true,
        ])
    }

    static var addressRetentionHours: Double { UserDefaults.standard.double(forKey: SettingsKeys.addressRetentionHours) }

    static func current() -> CostSettings {
        let d = UserDefaults.standard
        return CostSettings(
            costPerKm: d.double(forKey: SettingsKeys.costPerKm),
            minRevenuePerKm: d.double(forKey: SettingsKeys.minRevenuePerKm),
            minRevenuePerHour: d.double(forKey: SettingsKeys.minRevenuePerHour)
        )
    }

    static var soundEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.soundEnabled) }
    static var riskAlertEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.riskAlertEnabled) }
    static var routeCheckEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.routeCheckEnabled) }
    static var notifyOnlyGreenYellow: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.notifyOnlyGreenYellow) }
}
