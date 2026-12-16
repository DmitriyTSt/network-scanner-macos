import CoreLocation
import Observation

/// Доступ к геолокации: без него macOS не сообщает название сети Wi-Fi. Координаты не запрашиваются.
@Observable
final class LocationPermission: NSObject, CLLocationManagerDelegate {
    private(set) var status: CLAuthorizationStatus

    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let manager = CLLocationManager()

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
    }

    var isAuthorized: Bool { status == .authorizedAlways || status == .authorized }

    /// Система ещё покажет свой диалог. После отказа доступ меняется только в Системных настройках.
    var canRequest: Bool { status == .notDetermined }

    func request() {
        manager.requestWhenInUseAuthorization()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        status = manager.authorizationStatus
        onChange()
    }
}
