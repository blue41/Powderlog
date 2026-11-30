import Foundation

enum Difficulty: String, Codable, CaseIterable, Sendable, Comparable {
    case novice, easy, intermediate, advanced, expert, freeride, unknown

    var rank: Int { Difficulty.allCases.firstIndex(of: self) ?? 0 }
    static func < (a: Difficulty, b: Difficulty) -> Bool { a.rank < b.rank }

    var label: String {
        switch self {
        case .novice: "Beginner"
        case .easy: "Easy"
        case .intermediate: "Intermediate"
        case .advanced: "Advanced"
        case .expert: "Expert"
        case .freeride: "Freeride"
        case .unknown: "Unrated"
        }
    }
}

struct Trail: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var difficulty: Difficulty
    /// Ordered top to bottom once elevations are known.
    var coords: [Coord]
    /// Metres above sea level per coordinate; empty until elevation has been fetched.
    var elevs: [Double] = []
    var groomed: Bool?

    var length: Double { Geo.length(coords) }
    var vertical: Double { guard let a = elevs.first, let b = elevs.last else { return 0 }; return abs(a - b) }
    /// Average slope in degrees.
    var pitch: Double {
        let l = length
        return l > 0 ? atan2(vertical, l) * 180 / .pi : 0
    }
}

struct Lift: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    /// OpenStreetMap aerialway value, e.g. "chair_lift", "gondola".
    var kind: String
    /// Ordered bottom to top once elevations are known.
    var coords: [Coord]
    var elevs: [Double] = []
    var capacity: Int?
    var occupancy: Int?

    var length: Double { Geo.length(coords) }
    var vertical: Double { guard let a = elevs.first, let b = elevs.last else { return 0 }; return abs(b - a) }

    var kindLabel: String {
        switch kind {
        case "chair_lift": occupancy.map { "\($0)-seat chair" } ?? "Chairlift"
        case "gondola": "Gondola"
        case "cable_car": "Cable car"
        case "mixed_lift": "Chondola"
        case "drag_lift", "t-bar": "T-bar"
        case "j-bar": "J-bar"
        case "platter": "Platter"
        case "rope_tow": "Rope tow"
        case "magic_carpet": "Carpet"
        case "funicular": "Funicular"
        default: kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

/// Trails and lifts for one resort, in a form the map, the matcher and the simulator share.
struct ResortMap: Codable, Hashable, Sendable {
    var trails: [Trail] = []
    var lifts: [Lift] = []
    var fetched: Date?
    /// Where the geometry came from, shown as attribution.
    var attribution: String = "© OpenStreetMap contributors"

    var allCoords: [Coord] { trails.flatMap(\.coords) + lifts.flatMap(\.coords) }
    var bounds: Geo.Bounds? { Geo.bounds(allCoords) }
    var hasElevation: Bool { trails.contains { !$0.elevs.isEmpty } }

    var summit: Double? { (trails.flatMap(\.elevs) + lifts.flatMap(\.elevs)).max() }
    var base: Double? { (trails.flatMap(\.elevs) + lifts.flatMap(\.elevs)).min() }

    struct Summary: Hashable, Sendable {
        var trailCount = 0
        var liftCount = 0
        var totalLength: Double = 0
        var byDifficulty: [Difficulty: Int] = [:]
        var longest: Trail?
        var steepest: Trail?
    }

    /// Named trails are counted once even when OSM splits them into several ways.
    var summary: Summary {
        var s = Summary()
        var seen = Set<String>()
        for t in trails {
            s.totalLength += t.length
            let key = t.name.isEmpty ? t.id : t.name
            if seen.insert(key).inserted {
                s.trailCount += 1
                s.byDifficulty[t.difficulty, default: 0] += 1
            }
        }
        s.liftCount = lifts.count
        s.longest = trails.max { $0.length < $1.length }
        s.steepest = trails.filter { $0.length > 150 && !$0.elevs.isEmpty }.max { $0.pitch < $1.pitch }
        return s
    }

    /// Flips trails to run downhill and lifts uphill, using their elevations.
    mutating func orient() {
        for i in trails.indices {
            if let a = trails[i].elevs.first, let b = trails[i].elevs.last, a < b {
                trails[i].coords.reverse(); trails[i].elevs.reverse()
            }
        }
        for i in lifts.indices {
            if let a = lifts[i].elevs.first, let b = lifts[i].elevs.last, a > b {
                lifts[i].coords.reverse(); lifts[i].elevs.reverse()
            }
        }
    }

    /// The trail closest to most of the given points, if they stay near one.
    func matchTrail(_ pts: [Coord], tolerance: Double = 35) -> Trail? {
        guard !pts.isEmpty, !trails.isEmpty else { return nil }
        let step = max(1, pts.count / 24)
        var votes: [String: Int] = [:]
        var byName: [String: Trail] = [:]
        var samples = 0
        for i in stride(from: 0, to: pts.count, by: step) {
            samples += 1
            var best: (Double, Trail)?
            for t in trails {
                let d = Geo.distanceToLine(pts[i], t.coords)
                if d < tolerance, d < (best?.0 ?? .infinity) { best = (d, t) }
            }
            if let (_, t) = best {
                let key = t.name.isEmpty ? t.id : t.name
                votes[key, default: 0] += 1
                byName[key] = byName[key] ?? t
            }
        }
        guard let top = votes.max(by: { $0.value < $1.value }), top.value * 4 >= samples else { return nil }
        return byName[top.key]
    }

    func matchLift(_ pts: [Coord], tolerance: Double = 45) -> Lift? {
        guard !pts.isEmpty else { return nil }
        let step = max(1, pts.count / 12)
        var best: (Double, Lift)?
        for l in lifts {
            var sum = 0.0, n = 0.0
            for i in stride(from: 0, to: pts.count, by: step) { sum += Geo.distanceToLine(pts[i], l.coords); n += 1 }
            let mean = sum / max(1, n)
            if mean < tolerance, mean < (best?.0 ?? .infinity) { best = (mean, l) }
        }
        return best?.1
    }
}

/// Reads the JSON the Overpass API returns for piste and aerialway ways (`out geom tags`).
enum OverpassParser {
    private struct Response: Decodable {
        struct Element: Decodable {
            struct Node: Decodable { var lat: Double; var lon: Double }
            var type: String
            var id: Int
            var tags: [String: String]?
            var geometry: [Node]?
        }
        var elements: [Element]
        /// Set when the server gave up, e.g. "runtime error: Query timed out…". It still answers 200.
        var remark: String?
    }

    enum Failure: Error, LocalizedError, Equatable {
        /// The server ran out of time or memory and returned nothing usable.
        case serverGaveUp(String)

        var errorDescription: String? { "The trail data service could not finish this request. Try again in a moment." }
    }

    static func query(center: Coord, radius: Int) -> String {
        let a = "(around:\(radius),\(center.lat),\(center.lon))"
        return "[out:json][timeout:60];(way[\"piste:type\"=\"downhill\"]\(a);way[\"aerialway\"]\(a););out geom tags;"
    }

    static let liftKinds: Set<String> = [
        "chair_lift", "gondola", "cable_car", "mixed_lift", "drag_lift", "t-bar", "j-bar", "platter", "rope_tow",
        "magic_carpet", "funicular",
    ]

    static func parse(_ data: Data) throws -> ResortMap {
        let r = try JSONDecoder().decode(Response.self, from: data)
        // A timed-out query comes back as a normal reply with no elements; treating that as "no trails
        // here" would cache an empty resort.
        if let remark = r.remark, r.elements.isEmpty { throw Failure.serverGaveUp(remark) }
        var map = ResortMap()
        for e in r.elements where e.type == "way" {
            guard let g = e.geometry, g.count > 1 else { continue }
            let tags = e.tags ?? [:]
            let coords = g.map { Coord(lat: $0.lat, lon: $0.lon) }
            if let kind = tags["aerialway"] {
                guard liftKinds.contains(kind) else { continue }
                map.lifts.append(Lift(
                    id: "w\(e.id)", name: tags["name"] ?? "Lift", kind: kind, coords: coords,
                    capacity: tags["aerialway:capacity"].flatMap(Int.init), occupancy: tags["aerialway:occupancy"].flatMap(Int.init)))
            } else if tags["piste:type"] == "downhill" {
                // Areas (closed ways tagged as polygons) are bowls and glades, not centre lines.
                if tags["area"] == "yes" { continue }
                let diff = Difficulty(rawValue: tags["piste:difficulty"] ?? "") ?? .unknown
                let grooming = tags["piste:grooming"]
                map.trails.append(Trail(
                    id: "w\(e.id)", name: tags["piste:name"] ?? tags["name"] ?? "", difficulty: diff, coords: coords,
                    groomed: grooming.map { $0 != "backcountry" && $0 != "no" }))
            }
        }
        map.fetched = Date()
        return map
    }
}
