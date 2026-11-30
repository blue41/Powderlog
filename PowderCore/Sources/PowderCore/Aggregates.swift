import Foundation

/// Totals across many days: a season, a lifetime, or one friend's season.
struct Totals: Codable, Hashable, Sendable {
    var days = 0
    var runs = 0
    var lifts = 0
    var vertical: Double = 0
    var distance: Double = 0
    var runTime: TimeInterval = 0
    var liftTime: TimeInterval = 0
    var topSpeed: Double = 0
    var calories: Double = 0
    var maxAlt: Double = 0
    var tallestRun: Double = 0
    var longestRun: Double = 0
    var bestDayVertical: Double = 0
    var resorts: Set<String> = []

    var avgVerticalPerDay: Double { days > 0 ? vertical / Double(days) : 0 }
    var avgRunsPerDay: Double { days > 0 ? Double(runs) / Double(days) : 0 }

    init() {}

    init(_ recordings: some Sequence<Recording>) {
        var seenDays = Set<String>()
        let cal = Calendar(identifier: .gregorian)
        for r in recordings {
            let c = cal.dateComponents([.year, .month, .day], from: r.start)
            seenDays.insert("\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)")
            runs += r.stats.runs
            lifts += r.stats.lifts
            vertical += r.stats.vertical
            distance += r.stats.distance
            runTime += r.stats.runTime
            liftTime += r.stats.liftTime
            topSpeed = max(topSpeed, r.stats.topSpeed)
            calories += r.stats.calories
            maxAlt = max(maxAlt, r.stats.maxAlt)
            tallestRun = max(tallestRun, r.stats.tallestRun)
            longestRun = max(longestRun, r.stats.longestRun)
            bestDayVertical = max(bestDayVertical, r.stats.vertical)
            if let n = r.resortName { resorts.insert(n) }
        }
        days = seenDays.count
    }
}

/// The eight stats friends are ranked on.
enum LeaderboardStat: String, CaseIterable, Identifiable, Sendable {
    case vertical, distance, days, runs, topSpeed, runTime, tallestRun, bestDay
    var id: String { rawValue }

    var label: String {
        switch self {
        case .vertical: "Vertical"
        case .distance: "Distance"
        case .days: "Days"
        case .runs: "Runs"
        case .topSpeed: "Top speed"
        case .runTime: "Time on snow"
        case .tallestRun: "Tallest run"
        case .bestDay: "Biggest day"
        }
    }

    func value(_ t: Totals) -> Double {
        switch self {
        case .vertical: t.vertical
        case .distance: t.distance
        case .days: Double(t.days)
        case .runs: Double(t.runs)
        case .topSpeed: t.topSpeed
        case .runTime: t.runTime
        case .tallestRun: t.tallestRun
        case .bestDay: t.bestDayVertical
        }
    }
}

struct LeaderboardEntry: Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var isMe: Bool
    var value: Double
    var rank: Int
}

enum Leaderboard {
    /// Ranks highest first; ties share a rank.
    static func rank(_ people: [(id: String, name: String, isMe: Bool, totals: Totals)], by stat: LeaderboardStat) -> [LeaderboardEntry] {
        let sorted = people.map { ($0, stat.value($0.totals)) }.sorted { $0.1 > $1.1 }
        var out: [LeaderboardEntry] = []
        for (i, (p, v)) in sorted.enumerated() {
            let rank = i > 0 && out[i - 1].value == v ? out[i - 1].rank : i + 1
            out.append(LeaderboardEntry(id: p.id, name: p.name, isMe: p.isMe, value: v, rank: rank))
        }
        return out
    }
}

enum SeasonMath {
    static func group(_ recordings: [Recording]) -> [Season: [Recording]] {
        Dictionary(grouping: recordings) { Season(containing: $0.start) }
    }

    /// Running vertical total by day-of-season, for comparing how two seasons unfolded.
    static func cumulativeVertical(_ recordings: [Recording], season: Season) -> [(day: Int, vertical: Double)] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let origin = cal.date(from: DateComponents(year: season.startYear, month: 11, day: 1)) else { return [] }
        var sum = 0.0
        return recordings.sorted { $0.start < $1.start }.map { r in
            sum += r.stats.vertical
            return (max(0, cal.dateComponents([.day], from: origin, to: r.start).day ?? 0), sum)
        }
    }

    /// Fractional change from `old` to `new`, nil when there is nothing to compare against.
    static func change(_ new: Double, _ old: Double) -> Double? { old > 0 ? (new - old) / old : nil }
}

/// Elevation profile and grade along a drawn route.
struct RouteProfile: Hashable, Sendable {
    struct Leg: Hashable, Sendable {
        var distance: Double
        var climb: Double
        /// Slope in degrees; positive is uphill.
        var grade: Double
    }

    var legs: [Leg] = []
    var distance: Double = 0
    var ascent: Double = 0
    var descent: Double = 0
    var maxGrade: Double = 0
    /// Cumulative distance at each vertex, for charting.
    var cumulative: [Double] = []

    init(coords: [Coord], elevs: [Double]) {
        guard coords.count > 1, elevs.count == coords.count else { return }
        cumulative = [0]
        for i in 1..<coords.count {
            let d = Geo.distance(coords[i - 1], coords[i])
            let dz = elevs[i] - elevs[i - 1]
            let g = d > 0 ? atan2(dz, d) * 180 / .pi : 0
            legs.append(Leg(distance: d, climb: dz, grade: g))
            distance += d
            if dz > 0 { ascent += dz } else { descent -= dz }
            if d > 15 { maxGrade = max(maxGrade, abs(g)) }
            cumulative.append(distance)
        }
    }

    /// Avalanche-terrain style banding for slope angle.
    static func band(_ degrees: Double) -> Int {
        switch abs(degrees) {
        case ..<15: 0
        case ..<25: 1
        case ..<30: 2
        case ..<35: 3
        case ..<40: 4
        default: 5
        }
    }
}

/// A square grid of elevations and the slope and aspect derived from it, for terrain overlays.
struct TerrainGrid: Hashable, Sendable, Codable {
    var bounds: Geo.Bounds
    var rows: Int
    var cols: Int
    /// Row-major, south to north, west to east.
    var elevs: [Double]

    func coord(row: Int, col: Int) -> Coord {
        Coord(
            lat: bounds.minLat + (bounds.maxLat - bounds.minLat) * Double(row) / Double(max(1, rows - 1)),
            lon: bounds.minLon + (bounds.maxLon - bounds.minLon) * Double(col) / Double(max(1, cols - 1)))
    }

    static func sampleCoords(bounds: Geo.Bounds, rows: Int, cols: Int) -> [Coord] {
        let g = TerrainGrid(bounds: bounds, rows: rows, cols: cols, elevs: [])
        return (0..<rows).flatMap { r in (0..<cols).map { g.coord(row: r, col: $0) } }
    }

    struct Cell: Hashable, Sendable {
        var row: Int
        var col: Int
        /// Slope in degrees.
        var slope: Double
        /// Downhill direction in degrees from north.
        var aspect: Double
        var elevation: Double
    }

    /// Slope and aspect per cell from central differences.
    func cells() -> [Cell] {
        guard rows > 2, cols > 2, elevs.count == rows * cols else { return [] }
        let dy = Geo.distance(coord(row: 0, col: 0), coord(row: 1, col: 0))
        let dx = Geo.distance(coord(row: 0, col: 0), coord(row: 0, col: 1))
        var out: [Cell] = []
        for r in 0..<rows {
            for c in 0..<cols {
                let r0 = max(0, r - 1), r1 = min(rows - 1, r + 1), c0 = max(0, c - 1), c1 = min(cols - 1, c + 1)
                let dzdx = (elevs[r * cols + c1] - elevs[r * cols + c0]) / (dx * Double(c1 - c0))
                let dzdy = (elevs[r1 * cols + c] - elevs[r0 * cols + c]) / (dy * Double(r1 - r0))
                let slope = atan(hypot(dzdx, dzdy)) * 180 / .pi
                var aspect = atan2(-dzdx, -dzdy) * 180 / .pi
                if aspect < 0 { aspect += 360 }
                out.append(Cell(row: r, col: c, slope: slope, aspect: aspect, elevation: elevs[r * cols + c]))
            }
        }
        return out
    }

    /// 0…1 score for how well a slope holds snow: high, shaded (pole-facing) and not too steep scores best.
    static func snowPreservation(_ cell: Cell, minElev: Double, maxElev: Double, northernHemisphere: Bool) -> Double {
        let height = maxElev > minElev ? (cell.elevation - minElev) / (maxElev - minElev) : 0.5
        let poleward = northernHemisphere ? cos(cell.aspect * .pi / 180) : -cos(cell.aspect * .pi / 180)
        let shade = cell.slope < 3 ? 0.5 : (poleward + 1) / 2
        return max(0, min(1, 0.55 * shade + 0.45 * height))
    }

    /// 0…1 score for how early a slope catches morning sun: east-facing scores best.
    static func firstLight(_ cell: Cell) -> Double {
        cell.slope < 3 ? 0.5 : (sin(cell.aspect * .pi / 180) + 1) / 2
    }
}
