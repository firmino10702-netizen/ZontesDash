import CoreLocation
import Foundation
import MapKit

/// ดึงตำแหน่ง ความเร็ว (km/h) และทิศทาง สำหรับแสดงบน Map HUD
@MainActor
final class LocationHUDManager: NSObject, ObservableObject {
    @Published var speedKmh: Double = 0
    @Published var headingDeg: Double = 0
    @Published var coordinate: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 8.4304, longitude: 98.5255)
    @Published var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 8.4304, longitude: 98.5255),
        span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
    )

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
    }

    func requestAndStart() {
        manager.requestAlwaysAuthorization()
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
    }
}

extension LocationHUDManager: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let speed = max(0, loc.speed * 3.6)
        Task { @MainActor in
            coordinate = loc.coordinate
            speedKmh = speed
            region.center = loc.coordinate
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in
            headingDeg = heading
        }
    }
}
