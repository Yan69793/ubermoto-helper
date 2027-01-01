import CoreTransferable
import Foundation
import SwiftData
import UniformTypeIdentifiers

/// Exportação do histórico para análise fora do aparelho (pesquisa de 10/12/2026).
/// Só números, veredito, aceite, conferência da leitura e níveis de risco. Endereço, texto lido e
/// nome de área ficam de fora: endereço é dado de terceiro, e área mais horário localizaria a corrida.
enum HistoryExport {

    struct Row: Codable, Equatable, Sendable {
        let date: Date
        let fare: Double
        let pickupKm: Double
        let tripKm: Double
        let pickupMin: Double?
        let tripMin: Double?
        let pickupUnknown: Bool
        let costPerKm: Double
        let revenuePerKm: Double
        let profit: Double
        let grossPerHour: Double?
        let verdict: String
        let accepted: Bool
        let readingLabel: String?
        let destinationRiskLevel: String?
        let routeRiskLevel: String?
        let platformPerKm: Double?
    }

    static func rows(from records: [OfferRecord]) -> [Row] {
        records
            .sorted { $0.date < $1.date }
            .map { r in
                Row(date: r.date, fare: r.fare, pickupKm: r.pickupKm, tripKm: r.tripKm,
                    pickupMin: r.pickupMin, tripMin: r.tripMin, pickupUnknown: r.pickupUnknown == true,
                    costPerKm: r.costPerKm, revenuePerKm: r.revenuePerKm, profit: r.profit,
                    grossPerHour: r.grossPerHour, verdict: r.verdictRaw, accepted: r.isAccepted,
                    readingLabel: r.readingLabel, destinationRiskLevel: r.riskLevel, routeRiskLevel: r.routeLevel,
                    platformPerKm: r.platformPerKm)
            }
    }

    static func data(_ rows: [Row]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(rows)
    }
}

/// Cópia do que o motorista digitou ou importou: viagens, turnos, custos e tempos medidos, mais os números das
/// ofertas. Viagem e tempo medido levam bairro e horário, como no banco, senão a cópia não serviria de cópia. Por isso
/// a tela avisa para guardar o arquivo em lugar próprio. Endereço, texto lido, nome e nota do passageiro não entram.
enum FullExport {

    struct Trip: Codable, Equatable, Sendable {
        let date: Date
        let fare: Double
        let vehicle: String
        let durationSec: Int?
        let km: Double?
        let surge: Double?
        let originBairro: String?
        let destinationBairro: String?
        let assumedDay: Bool
    }

    struct File: Codable {
        var version = 1
        let exportedAt: Date
        let trips: [Trip]
        let shifts: [WorkShift]
        /// Há turnos gravados que o app não conseguiu ler. Eles continuam no iPhone, mas não estão aqui.
        let shiftsUnreadable: Bool
        let costs: [String: Double]
        let serviceLog: String
        let avoidedBairros: [String]
        let preferredBairros: [String]
        let rideTimings: [RideTiming]
        let offers: [HistoryExport.Row]
        /// Quando a leitura esteve viva. Só horários. nil = cópia de antes do campo.
        let watch: [WatchSegment]?
        /// Dias que existem no iPhone e não deram para ler. Sem isto pareceriam dias sem leitura.
        let watchUnreadableDays: Int?
    }

    static let shiftsKey = "workShifts.v1"
    static let serviceLogKey = "nmax.log"
    static let costKeys = [SettingsKeys.costPerKm, SettingsKeys.minRevenuePerKm, SettingsKeys.minRevenuePerHour,
                           SettingsKeys.minProfitPerHour, SettingsKeys.maxPickupKm, SettingsKeys.maxPickupMinutes,
                           SettingsKeys.minFare, SettingsKeys.minPerKm, SettingsKeys.minPassengerRating, "workShiftGrossTarget",
                           "nmax.gas", "nmax.efficiency", "nmax.service", "nmax.rubber", "nmax.parts", "nmax.insurance",
                           "nmax.tax", "nmax.depreciation", "nmax.km", "nmax.next"]

    static func make(trips: [TripRecord], offers: [OfferRecord], watch: [WatchSegment] = [],
                     watchUnreadableDays: Int = 0, defaults: UserDefaults = .standard, now: Date = .now) -> File {
        let raw = defaults.data(forKey: shiftsKey) ?? Data()
        let shifts = raw.isEmpty ? [] : try? JSONDecoder().decode([WorkShift].self, from: raw)
        var costs: [String: Double] = [:]
        for key in costKeys where defaults.object(forKey: key) != nil { costs[key] = defaults.double(forKey: key) }
        return File(exportedAt: now,
                    trips: trips.sorted { $0.date < $1.date }.map {
                        Trip(date: $0.date, fare: $0.fare, vehicle: $0.vehicle, durationSec: $0.durationSec, km: $0.km,
                             surge: $0.surge, originBairro: $0.originBairro, destinationBairro: $0.destinationBairro,
                             assumedDay: $0.assumedDay)
                    },
                    shifts: shifts ?? [], shiftsUnreadable: shifts == nil, costs: costs,
                    serviceLog: defaults.string(forKey: serviceLogKey) ?? "",
                    avoidedBairros: defaults.stringArray(forKey: SettingsKeys.avoidedBairros) ?? [],
                    preferredBairros: defaults.stringArray(forKey: SettingsKeys.preferredBairros) ?? [],
                    rideTimings: RideTiming.load(defaults), offers: HistoryExport.rows(from: offers), watch: watch,
                    watchUnreadableDays: watchUnreadableDays)
    }

    static func data(_ file: File) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(file)
    }
}

/// Arquivo para o botão de compartilhar. Só é gerado quando o motorista toca, num contexto próprio.
struct FullExportFile: Transferable {
    let container: ModelContainer

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            let context = ModelContext(item.container)
            let watch = WatchStore.shared.all()
            let file = FullExport.make(trips: try context.fetch(FetchDescriptor<TripRecord>()),
                                       offers: try context.fetch(FetchDescriptor<OfferRecord>()),
                                       watch: watch.segments, watchUnreadableDays: watch.unreadable)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ubermoto-historico.json")
            try FullExport.data(file).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
