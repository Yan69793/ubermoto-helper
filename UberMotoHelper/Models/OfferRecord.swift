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
    var pickupUnknown: Bool?     // true = cartão só com distância total (99 Entrega)
    /// true = o motorista marcou que aceitou (botão "Aceitei" na notificação, no cartão ou no histórico).
    /// nil = só passou pela tela. Registro de antes de 07/12 fica nil e não entra nas contas de "Aceitas".
    var accepted: Bool?
    /// Liga a notificação ao registro, para o botão "Aceitei" achar a oferta certa.
    var uid: UUID?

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
        pickupUnknown = a.offer.pickupUnknown ? true : nil
        uid = UUID()
    }

    var verdict: Verdict { Verdict(rawValue: verdictRaw) ?? .yellow }
    var isAccepted: Bool { accepted == true }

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
        try? context.save()
        return true
    }

    /// A oferta mais recente, com ou sem destino lido. Filtrar só as com destino mostrava o endereço de uma
    /// oferta ANTERIOR como se fosse o da última (achado Alto da revisão do endereço, 07/12).
    static var latest: FetchDescriptor<OfferRecord> {
        var d = FetchDescriptor<OfferRecord>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        d.fetchLimit = 1
        return d
    }

    /// Apaga endereços e texto bruto (que também contém endereço) de ofertas mais velhas que `hours`.
    /// Mantém tarifa, km e cálculo. `hours <= 0` = guardar sempre.
    @MainActor
    static func purgeAddresses(olderThan hours: Double, in context: ModelContext, now: Date = .now) {
        guard hours > 0 else { return }
        let cutoff = now.addingTimeInterval(-hours * 3_600)
        let old = FetchDescriptor<OfferRecord>(predicate: #Predicate { $0.date < cutoff })
        guard let records = try? context.fetch(old) else { return }
        var changed = false
        for r in records where r.pickupAddress != nil || r.destinationAddress != nil || !r.rawText.isEmpty {
            r.pickupAddress = nil
            r.destinationAddress = nil
            r.rawText = ""
            changed = true
        }
        if changed { try? context.save() }
    }
}
