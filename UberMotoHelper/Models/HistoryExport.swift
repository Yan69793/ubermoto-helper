import CoreTransferable
import Foundation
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
    }

    static func rows(from records: [OfferRecord]) -> [Row] {
        records
            .sorted { $0.date < $1.date }
            .map { r in
                Row(date: r.date, fare: r.fare, pickupKm: r.pickupKm, tripKm: r.tripKm,
                    pickupMin: r.pickupMin, tripMin: r.tripMin, pickupUnknown: r.pickupUnknown == true,
                    costPerKm: r.costPerKm, revenuePerKm: r.revenuePerKm, profit: r.profit,
                    grossPerHour: r.grossPerHour, verdict: r.verdictRaw, accepted: r.isAccepted,
                    readingLabel: r.readingLabel, destinationRiskLevel: r.riskLevel, routeRiskLevel: r.routeLevel)
            }
    }

    static func data(_ rows: [Row]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(rows)
    }
}

/// Arquivo do histórico para o botão de compartilhar. O JSON só é gerado quando o motorista toca.
struct HistoryExportFile: Transferable {
    let rows: [HistoryExport.Row]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ubermoto-historico.json")
            try HistoryExport.data(item.rows).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
