import Foundation
import SwiftData

/// Viagem concluída importada de print do Uber Driver ("Histórico de ganhos" ou "Detalhes da viagem").
/// É o histórico do app desde 11/12/2026. Só o bairro de origem e destino é guardado, nunca o endereço:
/// endereço é dado do passageiro.
@Model
final class TripRecord {
    /// `TripKey`: minuto + tarifa. Print repetido atualiza, não duplica.
    var key: String
    var date: Date
    var fare: Double
    var vehicle: String
    var durationSec: Int?
    var km: Double?
    var surge: Double?
    var originBairro: String?
    var destinationBairro: String?
    /// true = o print não mostrava o dia e foi usado o dia escolhido na importação.
    var assumedDay: Bool
    var importedAt: Date

    init(_ r: ResolvedTrip, importedAt: Date = .now) {
        key = TripKey.make(date: r.date, fare: r.trip.fare)
        date = r.date
        fare = r.trip.fare
        vehicle = r.trip.vehicle
        durationSec = r.trip.durationSec
        km = r.trip.km
        surge = r.trip.surge
        originBairro = r.trip.originBairro
        destinationBairro = r.trip.destinationBairro
        assumedDay = r.assumedDay
        self.importedAt = importedAt
    }

    var figure: TripFigure {
        TripFigure(date: date, fare: fare, km: km, durationSec: durationSec, surge: surge)
    }

    /// Completa só o que está vazio. Dia lido no print vale mais que dia escolhido.
    func fillGaps(from r: ResolvedTrip) {
        if vehicle.isEmpty { vehicle = r.trip.vehicle }
        durationSec = durationSec ?? r.trip.durationSec
        km = km ?? r.trip.km
        surge = surge ?? r.trip.surge
        originBairro = originBairro ?? r.trip.originBairro
        destinationBairro = destinationBairro ?? r.trip.destinationBairro
        if !r.assumedDay { assumedDay = false }
    }

    /// Grava as viagens da revisão. Mesma chave atualiza a existente. Devolve quantas entraram e quantas
    /// só completaram uma que já existia. `saved` falso = o banco recusou e nada desta importação ficou.
    @MainActor
    @discardableResult
    static func save(_ trips: [ResolvedTrip], in context: ModelContext, now: Date = .now) -> (added: Int, updated: Int, saved: Bool) {
        var added = 0, updated = 0
        let saved = context.saveOrUndo("viagens importadas") {
            (added, updated) = merge(trips, in: context, now: now)
        }
        return saved ? (added, updated, true) : (0, 0, false)
    }

    @MainActor
    private static func merge(_ trips: [ResolvedTrip], in context: ModelContext, now: Date) -> (added: Int, updated: Int) {
        var added = 0, updated = 0
        var batch: [String: TripRecord] = [:]
        for trip in trips {
            let key = TripKey.make(date: trip.date, fare: trip.trip.fare)
            if let existing = batch[key] ?? find(key: key, in: context) {
                existing.fillGaps(from: trip)
                batch[key] = existing
                updated += 1
            } else if let existing = sameTripOtherDay(trip, in: context, batch: Array(batch.values)) {
                // Mesma hora e tarifa em outro dia, com um dos lados no dia escolhido: é a mesma viagem.
                // Dia lido no print corrige o escolhido; o contrário nunca.
                if existing.assumedDay && !trip.assumedDay {
                    existing.date = trip.date
                    existing.key = key
                }
                existing.fillGaps(from: trip)
                batch[existing.key] = existing
                updated += 1
            } else {
                let record = TripRecord(trip, importedAt: now)
                context.insert(record)
                batch[key] = record
                added += 1
            }
        }
        return (added, updated)
    }

    /// Registro com a mesma tarifa e o mesmo minuto do dia, até 7 dias de distância, quando um dos dois lados
    /// teve o dia escolhido na importação. Dois lados com dia lido em dias diferentes são viagens diferentes.
    @MainActor
    static func sameTripOtherDay(_ trip: ResolvedTrip, in context: ModelContext, batch: [TripRecord]) -> TripRecord? {
        let low = trip.trip.fare - 0.005, high = trip.trip.fare + 0.005
        let stored = (try? context.fetch(FetchDescriptor<TripRecord>(
            predicate: #Predicate { $0.fare > low && $0.fare < high }))) ?? []
        func minutes(_ r: TripRecord) -> Int { Int((r.date.timeIntervalSince(trip.date) / 60).rounded()) }
        let candidates = (batch + stored).filter { record in
            guard record.assumedDay || trip.assumedDay, abs(record.fare - trip.trip.fare) < 0.005 else { return false }
            // Km e tempo, quando os dois lados têm, precisam bater: mesmo minuto e tarifa sozinhos podem ser azar.
            if let a = record.km, let b = trip.trip.km, abs(a - b) > 0.005 { return false }
            if let a = record.durationSec, let b = trip.trip.durationSec, a != b { return false }
            let m = minutes(record)
            return m != 0 && m % 1_440 == 0 && abs(m) <= 7 * 1_440
        }
        return candidates.min { abs(minutes($0)) < abs(minutes($1)) }
    }

    @MainActor
    static func find(key: String, in context: ModelContext) -> TripRecord? {
        var d = FetchDescriptor<TripRecord>(predicate: #Predicate { $0.key == key })
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }
}
