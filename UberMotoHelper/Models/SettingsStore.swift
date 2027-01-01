import Foundation

/// Configurações em UserDefaults. As views usam @AppStorage com as mesmas chaves;
/// o pipeline de captura lê por aqui, fora da hierarquia de views.
enum SettingsKeys {
    static let costPerKm = "costPerKm"
    static let minRevenuePerKm = "minRevenuePerKm"
    static let minRevenuePerHour = "minRevenuePerHour"
    static let minProfitPerHour = "minProfitPerHour"
    static let compactMoto = "compactMoto"
    static let soundEnabled = "soundEnabled"
    static let addressRetentionHours = "addressRetentionHours"
    static let riskAlertEnabled = "riskAlertEnabled"
    static let routeCheckEnabled = "routeCheckEnabled"
    /// Endereço de casa do motorista, para o cálculo da volta vazia. Só neste iPhone.
    static let homeAddress = "homeAddress"
    /// Nomes de áreas da base que o motorista marcou como não sendo de risco.
    static let ignoredRiskZones = "ignoredRiskZones"
    /// Contraste 1,2 (CIColorControls) antes do OCR. Teste, desligado por padrão: ganho não medido aqui.
    static let ocrContrastBoost = "ocrContrastBoost"
    /// `preferBackgroundProcessing` do Vision. Teste, desligado por padrão: pode alongar a leitura.
    static let ocrPreferBackground = "ocrPreferBackground"
    /// O cartão fixado de destino some depois disso, para oferta de ontem não parecer de hoje.
    static let pinnedDestinationMaxHours = DestinationQueue.maxHours
    /// Botões do Waze. Desligado por padrão (pedido de 15/12/2026): o motorista usa a navegação da Uber.
    static let showWaze = "showWaze"
    /// Acompanha a corrida pelo painel do Uber: guarda a aceita em espaço vazio e faz a próxima virar atual.
    static let followRide = "followRide"
    /// Mantém os endereços guardados num aviso silencioso da Central de Notificações.
    static let pinnedNotice = "pinnedNotice"
    // Limites do motorista (relatório de 16/12/2026). 0 ou lista vazia = desligado. Tarifa e valor por km nascem ligados.
    static let maxPickupKm = "limit.pickupKm"
    static let maxPickupMinutes = "limit.pickupMinutes"
    static let minFare = "limit.fare"
    static let minPerKm = "limit.perKm"
    static let minPassengerRating = "limit.rating"
    static let avoidedBairros = "limit.avoidedBairros"
    static let preferredBairros = "limit.preferredBairros"
    /// R$/km e bairro do destino no detalhe do aviso. Desligado até o Yan preferir.
    static let decisionFirstNotice = "decisionFirstNotice"
}

enum SettingsStore {
    static func register() {
        UserDefaults.standard.register(defaults: [
            SettingsKeys.costPerKm: 0.40,
            // Igual ao mínimo por km abaixo. Com 1,20 a meta nascia sem efeito na oferta (30/12).
            SettingsKeys.minRevenuePerKm: 1.50,
            SettingsKeys.minRevenuePerHour: 25.0,
            // Pedido do Yan em 23/12: abaixo de R$ 10 ou de R$ 1,50 por km é NÃO VALE.
            SettingsKeys.minFare: 10.0,
            SettingsKeys.minPerKm: 1.50,
            SettingsKeys.soundEnabled: true,
            // Endereço é dado do passageiro. Padrão conservador: 24 h. 0 = guardar sempre.
            SettingsKeys.addressRetentionHours: 24.0,
            // Pedido do Yan em 07/12: alerta de área de risco ligado por padrão.
            SettingsKeys.riskAlertEnabled: true,
            // Fase 2 (pedido do Yan em 08/12): checar também o trajeto. Manda o endereço de busca à Apple.
            SettingsKeys.routeCheckEnabled: true,
            SettingsKeys.homeAddress: "",
            // Pedido do Yan em 08/12: o polígono "Humaitá" do IPP (4,6 mil m², colado na Rua Humaitá)
            // não é área de risco para ele. Editável em Ajustes.
            SettingsKeys.ignoredRiskZones: ["Humaitá"],
            SettingsKeys.ocrContrastBoost: false,
            SettingsKeys.ocrPreferBackground: false,
            SettingsKeys.showWaze: false,
            SettingsKeys.followRide: true,
            SettingsKeys.pinnedNotice: true,
        ])
    }

    static var homeAddress: String {
        (UserDefaults.standard.string(forKey: SettingsKeys.homeAddress) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var ignoredZones: [String] {
        get { UserDefaults.standard.stringArray(forKey: SettingsKeys.ignoredRiskZones) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKeys.ignoredRiskZones) }
    }

    static var ignoredZoneKeys: Set<String> { Set(ignoredZones.map(RiskZoneIndex.zoneKey)) }

    static var addressRetentionHours: Double { UserDefaults.standard.double(forKey: SettingsKeys.addressRetentionHours) }

    static func current() -> CostSettings {
        let d = UserDefaults.standard
        return CostSettings(
            costPerKm: d.double(forKey: SettingsKeys.costPerKm),
            minRevenuePerKm: d.double(forKey: SettingsKeys.minRevenuePerKm),
            minRevenuePerHour: d.double(forKey: SettingsKeys.minRevenuePerHour),
            minProfitPerHour: d.double(forKey: SettingsKeys.minProfitPerHour),
            limits: DriverLimits(
                maxPickupKm: d.double(forKey: SettingsKeys.maxPickupKm),
                maxPickupMinutes: d.double(forKey: SettingsKeys.maxPickupMinutes),
                minFare: d.double(forKey: SettingsKeys.minFare),
                minPerKm: d.double(forKey: SettingsKeys.minPerKm),
                minPassengerRating: d.double(forKey: SettingsKeys.minPassengerRating),
                avoidedBairros: d.stringArray(forKey: SettingsKeys.avoidedBairros) ?? [],
                preferredBairros: d.stringArray(forKey: SettingsKeys.preferredBairros) ?? [])
        )
    }

    static var soundEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.soundEnabled) }
    static var riskAlertEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.riskAlertEnabled) }
    static var routeCheckEnabled: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.routeCheckEnabled) }
    static var followRide: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.followRide) }
    static var pinnedNotice: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.pinnedNotice) }
    static var ocrContrastBoost: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.ocrContrastBoost) }
    static var ocrPreferBackground: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.ocrPreferBackground) }
}
