import Foundation

/// One location sample. Times are seconds since the reference date.
struct TrackPoint: Codable, Hashable, Sendable {
    var t: TimeInterval
    var lat: Double
    var lon: Double
    /// Metres above sea level.
    var alt: Double
    /// Metres per second; negative when the source did not report one.
    var speed: Double
    /// Beats per minute, when a heart-rate source was available.
    var hr: Double?

    var coord: Coord { Coord(lat: lat, lon: lon) }
    var date: Date { Date(timeIntervalSinceReferenceDate: t) }

    init(t: TimeInterval, lat: Double, lon: Double, alt: Double, speed: Double = -1, hr: Double? = nil) {
        self.t = t; self.lat = lat; self.lon = lon; self.alt = alt; self.speed = speed; self.hr = hr
    }
}

enum Sport: String, Codable, CaseIterable, Sendable, Identifiable {
    case ski, snowboard, telemark, splitboard, nordic
    var id: String { rawValue }
    var label: String {
        switch self {
        case .ski: "Ski"
        case .snowboard: "Snowboard"
        case .telemark: "Telemark"
        case .splitboard: "Splitboard"
        case .nordic: "Nordic"
        }
    }
}

enum SegmentKind: String, Codable, Sendable {
    case run, lift, idle
}

struct SegmentStats: Codable, Hashable, Sendable {
    var duration: TimeInterval = 0
    /// Metres along the ground.
    var distance: Double = 0
    /// Metres dropped (runs) or gained (lifts); always positive.
    var vertical: Double = 0
    var topSpeed: Double = 0
    var avgSpeed: Double = 0
    var startAlt: Double = 0
    var endAlt: Double = 0
    /// Average slope in degrees over the segment.
    var avgPitch: Double = 0
    /// Steepest sustained slope in degrees.
    var maxPitch: Double = 0
    var avgHR: Double?
    var maxHR: Double?
}

struct Segment: Codable, Hashable, Sendable, Identifiable {
    var id: Int
    var kind: SegmentKind
    /// Index range into the recording's points, inclusive of both ends.
    var start: Int
    var end: Int
    var startTime: TimeInterval
    var endTime: TimeInterval
    var stats: SegmentStats
    /// Matched trail or lift name, when a resort map was available.
    var name: String?
    var difficulty: Difficulty?
    /// 1-based number among segments of the same kind.
    var ordinal: Int = 0

    var range: ClosedRange<Int> { start...end }
}

struct DayStats: Codable, Hashable, Sendable {
    var runs = 0
    var lifts = 0
    /// Total metres descended on runs.
    var vertical: Double = 0
    /// Metres travelled on runs.
    var distance: Double = 0
    var liftDistance: Double = 0
    var topSpeed: Double = 0
    /// Mean speed while on runs.
    var avgSpeed: Double = 0
    var runTime: TimeInterval = 0
    var liftTime: TimeInterval = 0
    var idleTime: TimeInterval = 0
    var totalTime: TimeInterval = 0
    var maxAlt: Double = 0
    var minAlt: Double = 0
    var longestRun: Double = 0
    var tallestRun: Double = 0
    var maxPitch: Double = 0
    var calories: Double = 0
    var avgHR: Double?
    var maxHR: Double?
}

/// Day figures taken from another app's file that cannot be worked out from the day's runs and lift rides.
struct RecordedTotals: Codable, Hashable, Sendable {
    /// Seconds the other app counted as the recording, which leaves out time when it was stopped.
    var duration: TimeInterval?
    /// Metres above sea level.
    var peakAltitude: Double?
}

/// Everything about a day except the raw points, so lists load quickly.
struct Recording: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var start: Date
    var end: Date
    var sport: Sport
    var resortID: String?
    var resortName: String?
    var title: String?
    var notes: String = ""
    var stats: DayStats
    var segments: [Segment]
    var pointCount: Int
    /// Where the day came from: "recorded", "imported", "health", "sample" or "demo".
    var source: String = "recorded"
    var bounds: Geo.Bounds?
    /// Snow conditions the rider tagged the day with.
    var conditions: [String] = []
    /// A thinned outline of the track for lists, heatmaps and cards.
    var outline: [Coord] = []

    // Everything below was added after days were first stored, so it must stay optional to keep old logbooks readable.

    /// The workout this app saved to Apple Health for this day.
    var healthWorkoutID: UUID?
    var healthSavedAt: Date?
    /// Set when the day was imported from a workout another app or a watch recorded. Such days are never written back.
    var healthImportedFrom: UUID?
    /// Name of the app or device that recorded the imported workout.
    var healthSourceName: String?
    /// Active kilocalories measured by another device for this day's time window, read from Apple Health.
    var healthEnergy: Double?
    var energySource: Energy.Source?
    /// Where heart rate came from: "watch" (sent live by the watch app while recording), "health", "file" or "sample".
    var heartSource: String?
    /// Seconds in each of five heart-rate zones.
    var zoneSeconds: [Double]?
    /// When Apple Health was last asked for this day's heart rate and energy.
    var healthCheckedAt: Date?
    /// Set when runs and lifts were taken from another app's file instead of detected here, e.g. "slopes".
    /// Such boundaries are kept as they are when the day is re-matched to a trail map.
    var segmentSource: String?
    /// Set with `segmentSource` when the file also gave the day's own figures. Each run and lift ride then carries the
    /// other app's distance, vertical and speeds in its stats, and these totals replace the ones measured from the track.
    var recordedTotals: RecordedTotals?

    var runs: [Segment] { segments.filter { $0.kind == .run } }
    var liftRides: [Segment] { segments.filter { $0.kind == .lift } }
    var displayName: String { title ?? resortName ?? "Ski day" }
}

/// Winter seasons run July → June so one season is never split across two years.
struct Season: Hashable, Comparable, Sendable, Identifiable, Codable {
    /// The calendar year the season starts in (2026 means winter 2026/27 in the north).
    var startYear: Int
    var id: Int { startYear }
    var label: String { "\(startYear)/\(String(format: "%02d", (startYear + 1) % 100))" }

    static func < (a: Season, b: Season) -> Bool { a.startYear < b.startYear }

    init(startYear: Int) { self.startYear = startYear }

    init(containing date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) {
        let c = calendar.dateComponents([.year, .month], from: date)
        let y = c.year ?? 2000, m = c.month ?? 1
        startYear = m >= 7 ? y : y - 1
    }
}
