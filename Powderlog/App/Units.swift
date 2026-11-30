import CoreLocation
import Foundation

enum UnitSystem: String, CaseIterable, Identifiable, Codable {
    case metric, imperial
    var id: String { rawValue }
    var label: String { self == .metric ? "Metric (km, m)" : "Imperial (mi, ft)" }
}

/// Turns SI values from the engine into what the rider reads.
struct Units {
    var system: UnitSystem

    var speedUnit: String { system == .metric ? "km/h" : "mph" }
    var heightUnit: String { system == .metric ? "m" : "ft" }
    var distanceUnit: String { system == .metric ? "km" : "mi" }

    func speedValue(_ ms: Double) -> Double { system == .metric ? ms * 3.6 : ms * 2.236936 }
    func heightValue(_ m: Double) -> Double { system == .metric ? m : m * 3.28084 }
    func distanceValue(_ m: Double) -> Double { system == .metric ? m / 1000 : m / 1609.344 }

    func speed(_ ms: Double) -> String { String(format: "%.1f", speedValue(ms)) }
    func height(_ m: Double) -> String { Units.grouped(heightValue(m)) }
    func distance(_ m: Double) -> String {
        let v = distanceValue(m)
        return v >= 100 ? Units.grouped(v) : String(format: "%.1f", v)
    }

    func speedText(_ ms: Double) -> String { "\(speed(ms)) \(speedUnit)" }
    func heightText(_ m: Double) -> String { "\(height(m)) \(heightUnit)" }
    func distanceText(_ m: Double) -> String { "\(distance(m)) \(distanceUnit)" }
    func temperature(_ c: Double) -> String { system == .metric ? String(format: "%.0f°", c) : String(format: "%.0f°", c * 9 / 5 + 32) }
    func snow(_ cm: Double) -> String { system == .metric ? String(format: "%.0f cm", cm) : String(format: "%.1f in", cm / 2.54) }

    static func grouped(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v))"
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = Int(max(0, t).rounded())
        let h = s / 3600, m = (s % 3600) / 60
        return h > 0 ? "\(h)h \(String(format: "%02d", m))m" : "\(m)m \(String(format: "%02d", s % 60))s"
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(max(0, t).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func percent(_ f: Double) -> String {
        let p = (f * 100).rounded()
        return p == 0 ? "0%" : String(format: "%+.0f%%", p)
    }
}

extension Coord {
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    init(_ c: CLLocationCoordinate2D) { self.init(lat: c.latitude, lon: c.longitude) }
}

extension Date {
    var dayLabel: String { formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }
    var longDayLabel: String { formatted(.dateTime.weekday(.wide).month(.wide).day().year()) }
    var timeLabel: String { formatted(.dateTime.hour().minute()) }
}
