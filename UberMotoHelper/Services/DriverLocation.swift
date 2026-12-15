import CoreLocation
import Observation

/// Uma posição por toque, só com o app na tela. Não acompanha o motorista e não grava nada.
@MainActor
@Observable
final class DriverLocation: NSObject, CLLocationManagerDelegate {
    private(set) var coordinate: CLLocationCoordinate2D?
    private(set) var message: String?
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var wanted = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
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
        let last = locations.last?.coordinate
        MainActor.assumeIsolated { if let last { coordinate = last } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { message = "Não consegui a sua posição agora." }
    }
}
