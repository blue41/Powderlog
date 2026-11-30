import CoreLocation
import CoreMotion
import Foundation

/// Anything that can feed the recorder: real GPS, or a simulated day.
protocol LocationSource: AnyObject {
    var onPoint: ((TrackPoint) -> Void)? { get set }
    /// Human-readable problems, e.g. permission denied.
    var onProblem: ((String?) -> Void)? { get set }
    var isSimulated: Bool { get }
    func start()
    func stop()
}

/// GPS position with barometric altitude when the device has a barometer.
final class DeviceLocationSource: NSObject, LocationSource, CLLocationManagerDelegate {
    var onPoint: ((TrackPoint) -> Void)?
    var onProblem: ((String?) -> Void)?
    var isSimulated: Bool { false }

    private let manager = CLLocationManager()
    private let altimeter = CMAltimeter()
    /// Latest pressure-derived height relative to when recording started.
    private var relativeAltitude: Double?
    /// Slowly-adapting difference between GPS altitude and the barometer's relative height.
    private var baroOffset: Double?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: onProblem?("Location access is off. Turn it on in Settings to record.")
        default: begin()
        }
    }

    private func begin() {
        onProblem?(nil)
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                if let d = data { self?.relativeAltitude = d.relativeAltitude.doubleValue }
            }
        }
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        altimeter.stopRelativeAltitudeUpdates()
        relativeAltitude = nil
        baroOffset = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: begin()
        case .denied, .restricted: onProblem?("Location access is off. Turn it on in Settings to record.")
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for l in locations where l.horizontalAccuracy >= 0 && l.horizontalAccuracy < 60 {
            var alt = l.altitude
            if let rel = relativeAltitude, l.verticalAccuracy > 0 {
                // The barometer tracks changes precisely but drifts; GPS is noisy but unbiased. Blend them.
                let target = l.altitude - rel
                baroOffset = baroOffset.map { $0 + (target - $0) * 0.02 } ?? target
                alt = (baroOffset ?? target) + rel
            }
            onPoint?(TrackPoint(t: l.timestamp.timeIntervalSinceReferenceDate, lat: l.coordinate.latitude, lon: l.coordinate.longitude, alt: alt, speed: l.speed))
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .denied { onProblem?("Location access is off. Turn it on in Settings to record.") }
    }
}

/// Plays back a simulated ski day faster than real time, for trying the app away from snow.
final class ReplayLocationSource: LocationSource {
    var onPoint: ((TrackPoint) -> Void)?
    var onProblem: ((String?) -> Void)?
    var isSimulated: Bool { true }

    private let points: [TrackPoint]
    private var index = 0
    private var timer: Timer?
    /// Samples delivered per second of wall-clock time.
    var rate: Double

    init(points: [TrackPoint], rate: Double = 12) {
        self.points = points
        self.rate = rate
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / rate, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard index < points.count else { timer?.invalidate(); return }
            onPoint?(points[index])
            index += 1
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }
}
