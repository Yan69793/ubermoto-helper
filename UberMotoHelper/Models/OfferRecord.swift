import Foundation
import SwiftData

/// Histórico local das ofertas analisadas. Fica só no iPhone.
/// Endereços são dado de terceiro (o passageiro): nunca saem do aparelho.
@Model
final class OfferRecord {
    var date: Date
    var fare: Double
    var pickupKm: Double
    var tripKm: Double
    var pickupMin: Double?
    var tripMin: Double?
    var costPerKm: Double        // custo usado no cálculo, para o histórico não mudar se a config mudar
    var pickupCost: Double
    var revenuePerKm: Double
    var profit: Double
    var grossPerHour: Double?
    var verdictRaw: String
    var rawText: String          // texto do OCR, para afinar o parser depois
    // Opcionais novos: o SwiftData migra sozinho registros antigos (ficam nil).
    var pickupAddress: String?
    var destinationAddress: String?
    /// Bairro da busca e do destino, lidos junto com o endereço. Nos registros de antes, ao apagar o endereço.
    /// Ficam depois da limpeza: bairro não identifica o passageiro
    /// (mesma regra do `TripRecord`), e sem ele não dá para medir quanto vale terminar em cada região.
    var pickupBairro: String?
    var destinationBairro: String?
    var pickupUnknown: Bool?     // true = cartão só com distância total (99 Entrega)
    /// true = o motorista marcou que aceitou (botão "Aceitei" na notificação, no cartão ou no histórico).
    /// nil = só passou pela tela. Registro de antes de 07/12 fica nil e não entra nas contas de "Aceitas".
    var accepted: Bool?
    /// Liga a notificação ao registro, para o botão "Aceitei" achar a oferta certa.
    var uid: UUID?
    /// Conferência manual da leitura (pesquisa de 10/12/2026): "certa", "errada" ou nil (não conferida).
    /// É a verdade de campo para medir quantas ofertas o OCR leu errado.
    var readingLabel: String?
    /// "Est. de R$ x/km" impresso pela própria Uber. nil = não lido, ou registro de antes do campo.
    /// Fica depois da limpeza do texto: serve para medir se a cor do app diz algo que o cartão já não diz.
    var platformPerKm: Double?

    // Alerta de área de risco (fases 1 e 2). Nome de comunidade é dado público do IPP, não do passageiro,
    // então estes campos não entram na limpeza de endereços. Opcionais: registro antigo fica nil.
    var riskLevel: String?       // inside | near | clear | outside | unverified (destino)
    var riskZone: String?        // "Nome, Bairro" da área do destino
    var riskMeters: Double?      // distância da borda quando near
    var riskApproximate: Bool?   // a Apple só achou o bairro
    var routeLevel: String?      // inside | near | clear | unverified | nopickup (trajeto de carro)
    var routeZones: String?      // áreas tocadas pelo trajeto, separadas por " | "
    var routeAltClear: Bool?     // nil se ausente ou indeterminada
    var routeNotes: String?

    init(analysis a: OfferAnalysis, costPerKm: Double, rawText: String, date: Date = .now) {
        self.date = date
        fare = a.offer.fare
        pickupKm = a.offer.pickupKm
        tripKm = a.offer.tripKm
        pickupMin = a.offer.pickupMin
        tripMin = a.offer.tripMin
        self.costPerKm = costPerKm
        pickupCost = a.pickupCost
        revenuePerKm = a.revenuePerKm
        profit = a.profit
        grossPerHour = a.grossPerHour
        verdictRaw = a.verdict.rawValue
        self.rawText = rawText
        pickupAddress = a.offer.pickupAddress
        destinationAddress = a.offer.destinationAddress
        pickupBairro = Self.officialBairro(in: a.offer.pickupAddress)
        destinationBairro = Self.officialBairro(in: a.offer.destinationAddress)
        pickupUnknown = a.offer.pickupUnknown ? true : nil
        platformPerKm = a.offer.platformPerKm
        uid = UUID()
    }

    var verdict: Verdict { Verdict(rawValue: verdictRaw) ?? .yellow }
    var isAccepted: Bool { accepted == true }

    // MARK: Alerta de risco

    private static func place(_ name: String, _ bairro: String) -> String {
        bairro.isEmpty || bairro == name ? name : "\(name), \(bairro)"
    }

    /// Guarda o resultado da checagem do destino. nil = não deu para verificar.
    func setRisk(_ r: RiskAssessment?) {
        riskApproximate = r?.approximate
        riskZone = nil
        riskMeters = nil
        guard let r else { riskLevel = "unverified"; return }
        switch r.level {
        case .inside(let name, let bairro):
            riskLevel = "inside"; riskZone = Self.place(name, bairro)
        case .near(let name, let bairro, let meters):
            riskLevel = "near"; riskZone = Self.place(name, bairro); riskMeters = meters
        case .clear: riskLevel = "clear"
        case .outsideCoverage: riskLevel = "outside"
        }
    }

    /// Guarda o resultado da checagem do trajeto. Estado provisório (.idle, .checking) não é gravado.
    func setRoute(_ status: MonitorController.RouteStatus) {
        switch status {
        case .idle, .checking:
            break
        case .noPickup:
            routeLevel = "nopickup"; routeZones = nil; routeAltClear = nil
            routeNotes = nil
        case .unverified:
            routeLevel = "unverified"; routeZones = nil; routeAltClear = nil
            routeNotes = nil
        case .done(let a):
            if a.approximate {
                routeLevel = "unverified"; routeZones = nil; routeAltClear = nil
                routeNotes = "Endereço de embarque sem confirmação."
                return
            }
            let hits = a.primary.hits
            switch a.state {
            case .clear: routeLevel = "clear"
            case .indeterminate: routeLevel = "unverified"
            case .touchesArea: routeLevel = a.primary.entersAny ? "inside" : "near"
            }
            routeZones = hits.isEmpty ? nil : hits.map { Self.place($0.name, $0.bairro) }.joined(separator: " | ")
            routeNotes = a.state == .indeterminate ? RouteAssessment.unverifiedText : a.notes
            switch a.alternative {
            case .clear: routeAltClear = true
            case .touchesArea: routeAltClear = false
            case .indeterminate, nil: routeAltClear = nil
            }
        }
    }

    /// 0 = sem alerta, 1 = perto, 2 = dentro. O maior entre o destino e o trajeto.
    var riskSeverity: Int {
        func rank(_ level: String?) -> Int { level == "inside" ? 2 : level == "near" ? 1 : 0 }
        return max(rank(riskLevel), rank(routeLevel))
    }
    var hasRiskAlert: Bool { riskSeverity > 0 }

    /// Texto do destino para o detalhe do histórico. nil = a checagem não rodou nesta oferta.
    var destinationRiskText: String? {
        guard let riskLevel else { return nil }
        let zone = riskZone ?? "área mapeada"
        let approx = riskApproximate == true ? " (endereço aproximado)" : ""
        switch riskLevel {
        case "inside": return "Dentro de \(zone)\(approx)"
        case "near": return "Perto de \(zone), a \(Int((riskMeters ?? RiskZoneIndex.nearMeters).rounded())) m\(approx)"
        case "clear": return "Nenhuma favela mapeada a menos de \(Int(RiskZoneIndex.nearMeters)) m\(approx)"
        case "outside": return "Fora do município do Rio, sem mapa"
        default: return "Não verificado"
        }
    }

    /// Texto do trajeto de carro para o detalhe do histórico. nil = a checagem não rodou nesta oferta.
    var routeRiskText: String? {
        guard let routeLevel else { return nil }
        let zones = routeZones ?? "área mapeada"
        let alt = routeNotes.map { $0.isEmpty ? "" : " " + $0 } ?? ""
        switch routeLevel {
        case "inside": return "Passa por \(zones).\(alt)"
        case "near": return "Passa perto de \(zones).\(alt)"
        case "unverified": return routeNotes ?? "Não verificado"
        case "clear":
            // Registros antigos usavam apenas o retângulo de cobertura.
            guard routeNotes != nil else { return RouteAssessment.unverifiedText }
            return "Nenhuma favela mapeada a menos de \(Int(RiskZoneIndex.routeNearMeters)) m do trajeto de carro"
        case "nopickup": return "Sem endereço de busca na oferta"
        default: return "Não verificado"
        }
    }

    @MainActor
    static func record(uid: UUID, in context: ModelContext) -> OfferRecord? {
        let wanted: UUID? = uid
        var d = FetchDescriptor<OfferRecord>(predicate: #Predicate { $0.uid == wanted })
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }

    @MainActor
    static func saveRisk(_ risk: RiskAssessment?, uid: UUID, in context: ModelContext) {
        guard let r = record(uid: uid, in: context) else { return }
        r.setRisk(risk)
        context.saveReporting("risco da oferta")
    }

    @MainActor
    static func saveRoute(_ status: MonitorController.RouteStatus, uid: UUID, in context: ModelContext) {
        guard let r = record(uid: uid, in: context) else { return }
        r.setRoute(status)
        context.saveReporting("trajeto da oferta")
    }

    /// Resumo do histórico. Função pura para teste: a view só escolhe quais registros entram.
    struct Summary: Equatable {
        var count = 0
        var greenShare = 0.0
        var avgPickupCost = 0.0
        var avgRevenuePerKm = 0.0
        var totalFare = 0.0
        var totalProfit = 0.0
    }

    static func summary(of records: [OfferRecord]) -> Summary {
        guard !records.isEmpty else { return Summary() }
        let n = Double(records.count)
        return Summary(
            count: records.count,
            greenShare: Double(records.filter { $0.verdict == .green }.count) / n,
            avgPickupCost: records.map(\.pickupCost).reduce(0, +) / n,
            avgRevenuePerKm: records.map(\.revenuePerKm).reduce(0, +) / n,
            totalFare: records.map(\.fare).reduce(0, +),
            totalProfit: records.map(\.profit).reduce(0, +))
    }

    /// Marca pelo uid vindo da notificação. Devolve false se o registro não existe mais.
    @MainActor
    @discardableResult
    static func setAccepted(_ value: Bool, uid: UUID, in context: ModelContext) -> Bool {
        let wanted: UUID? = uid
        var d = FetchDescriptor<OfferRecord>(predicate: #Predicate { $0.uid == wanted })
        d.fetchLimit = 1
        guard let record = try? context.fetch(d).first else { return false }
        record.accepted = value ? true : nil
        context.saveReporting("aceite")
        return true
    }

    /// A oferta mais recente, com ou sem destino lido. Filtrar só as com destino mostrava o endereço de uma
    /// oferta ANTERIOR como se fosse o da última (achado Alto da revisão do endereço, 07/12).
    static var latest: FetchDescriptor<OfferRecord> {
        var d = FetchDescriptor<OfferRecord>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        d.fetchLimit = 1
        return d
    }

    /// Só nome que está na lista da Prefeitura. Isto fica guardado sem prazo, e o pedaço antes da cidade às vezes é
    /// rua, nome de pessoa ou a cidade repetida.
    private static func officialBairro(in address: String?) -> String? {
        RideTiming.bairro(in: address).flatMap(DriverLimits.officialBairro)
    }

    /// Para o endereço que chegou depois do registro e para o registro de antes do campo existir. Não troca o que já tem.
    func fillBairros() {
        pickupBairro = pickupBairro ?? Self.officialBairro(in: pickupAddress)
        destinationBairro = destinationBairro ?? Self.officialBairro(in: destinationAddress)
    }

    /// Apaga endereços e texto bruto (que também contém endereço) de ofertas mais velhas que `hours`.
    /// Mantém tarifa, km, cálculo e só o bairro. `hours <= 0` = guardar sempre.
    @MainActor
    @discardableResult
    static func purgeAddresses(olderThan hours: Double, in context: ModelContext, now: Date = .now) -> [UUID] {
        guard hours > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-hours * 3_600)
        let old = FetchDescriptor<OfferRecord>(predicate: #Predicate { $0.date < cutoff })
        guard let records = try? context.fetch(old) else { return [] }
        var purged: [UUID] = []
        var changed = false
        for r in records where r.pickupAddress != nil || r.destinationAddress != nil || !r.rawText.isEmpty {
            r.fillBairros()
            r.pickupAddress = nil
            r.destinationAddress = nil
            r.rawText = ""
            changed = true
            if let uid = r.uid { purged.append(uid) }
        }
        if changed { context.saveReporting("limpeza de endereços") }
        return purged
    }
}

extension OfferRecord {
    /// Valores de `readingLabel`.
    static let readingRight = "certa"
    static let readingWrong = "errada"
}
