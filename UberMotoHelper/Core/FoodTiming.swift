import Foundation

/// Só entregas medidas pelo motorista, do aceite à entrega, incluindo a espera.
struct FoodTiming: Codable, Identifiable {
    var id = UUID()
    var measuredAt = Date.now
    let km: Double
    let minutes: Double

    static func median(km: Double, samples: [FoodTiming], now: Date = .now) -> (minutes: Double, count: Int)? {
        guard km.isFinite, km > 0 else { return nil }
        let times = samples.filter {
            let age = now.timeIntervalSince($0.measuredAt)
            return age >= 0 && age <= 30 * 86400 && abs($0.km - km) <= km * 0.20 &&
                $0.minutes > 0 && $0.minutes.isFinite
        }.map(\.minutes).sorted()
        guard times.count >= 5 else { return nil }
        let mid = times.count / 2
        return ((times[(times.count - 1) / 2] + times[mid]) / 2, times.count)
    }
}
