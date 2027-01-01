import CoreLocation
import Observation

/// Uma posição por toque, só com o app na tela. Não acompanha o motorista e não grava nada.
@MainActor
@Observable
final class DriverLocation: NSObject, CLLocationManagerDelegate {
    private(set) var coordinate: CLLocationCoordinate2D?
    /// Quando a posição foi lida. Depois de `lifetime`, ou com o app fora da tela, ela é descartada.
    private(set) var readAt: Date?
    static let lifetime: TimeInterval = 180
    private(set) var message: String?
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var wanted = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func clear() {
        coordinate = nil
        readAt = nil
    }

    func request() {
        wanted = true
        message = nil
        proceed()
    }

    private func proceed() {
        guard wanted else { return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            wanted = false
            manager.requestLocation()
        default:
            wanted = false
            message = "Localização negada. Libere em Ajustes do iPhone, UberMoto Helper."
        }
    }

    // O gerenciador nasce na main, então estes retornos chegam na main.
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { proceed() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let last = locations.last
        let coordinate = last?.coordinate, time = last?.timestamp
        MainActor.assumeIsolated {
            // O sistema pode entregar uma posição guardada de antes do toque.
            guard let coordinate, let time, Date.now.timeIntervalSince(time) < Self.lifetime else {
                message = "Não consegui a sua posição agora."
                return
            }
            self.coordinate = coordinate
            self.readAt = time
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { message = "Não consegui a sua posição agora." }
    }
}
