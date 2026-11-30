import Foundation

/// A WGS84 coordinate. Kept free of CoreLocation so the core builds and tests anywhere.
struct Coord: Codable, Hashable, Sendable {
    var lat: Double
    var lon: Double
}

enum Geo {
    static let earthRadius = 6_371_000.0

    /// Great-circle distance in metres.
    static func distance(_ a: Coord, _ b: Coord) -> Double {
        let p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180
        let dp = p2 - p1
        let dl = (b.lon - a.lon) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    /// Initial bearing from `a` to `b` in degrees, 0 = north, clockwise.
    static func bearing(_ a: Coord, _ b: Coord) -> Double {
        let p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180
        let dl = (b.lon - a.lon) * .pi / 180
        let y = sin(dl) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        let d = atan2(y, x) * 180 / .pi
        return d < 0 ? d + 360 : d
    }

    /// Moves `metres` from `c` along `bearing` degrees.
    static func offset(_ c: Coord, metres: Double, bearing: Double) -> Coord {
        let br = bearing * .pi / 180
        let dLat = metres * cos(br) / earthRadius
        let dLon = metres * sin(br) / (earthRadius * cos(c.lat * .pi / 180))
        return Coord(lat: c.lat + dLat * 180 / .pi, lon: c.lon + dLon * 180 / .pi)
    }

    static func lerp(_ a: Coord, _ b: Coord, _ f: Double) -> Coord {
        Coord(lat: a.lat + (b.lat - a.lat) * f, lon: a.lon + (b.lon - a.lon) * f)
    }

    /// Length of a polyline in metres.
    static func length(_ line: [Coord]) -> Double {
        guard line.count > 1 else { return 0 }
        var d = 0.0
        for i in 1..<line.count { d += distance(line[i - 1], line[i]) }
        return d
    }

    /// Local east/north metres relative to an origin (equirectangular; fine at resort scale).
    static func local(_ c: Coord, origin: Coord) -> (x: Double, y: Double) {
        let x = (c.lon - origin.lon) * .pi / 180 * earthRadius * cos(origin.lat * .pi / 180)
        let y = (c.lat - origin.lat) * .pi / 180 * earthRadius
        return (x, y)
    }

    /// Shortest distance in metres from `p` to the segment `a`–`b`.
    static func distanceToSegment(_ p: Coord, _ a: Coord, _ b: Coord) -> Double {
        let pp = local(p, origin: a), bb = local(b, origin: a)
        let len2 = bb.x * bb.x + bb.y * bb.y
        guard len2 > 0 else { return hypot(pp.x, pp.y) }
        let t = max(0, min(1, (pp.x * bb.x + pp.y * bb.y) / len2))
        return hypot(pp.x - t * bb.x, pp.y - t * bb.y)
    }

    static func distanceToLine(_ p: Coord, _ line: [Coord]) -> Double {
        guard line.count > 1 else { return line.first.map { distance(p, $0) } ?? .infinity }
        var best = Double.infinity
        for i in 1..<line.count { best = min(best, distanceToSegment(p, line[i - 1], line[i])) }
        return best
    }

    /// Resamples a polyline so consecutive points are at most `step` metres apart.
    static func densify(_ line: [Coord], step: Double) -> [Coord] {
        guard line.count > 1 else { return line }
        var out = [line[0]]
        for i in 1..<line.count {
            let d = distance(line[i - 1], line[i])
            let n = max(1, Int((d / step).rounded(.up)))
            for k in 1...n { out.append(lerp(line[i - 1], line[i], Double(k) / Double(n))) }
        }
        return out
    }

    struct Bounds: Codable, Hashable, Sendable {
        var minLat, minLon, maxLat, maxLon: Double
        var center: Coord { Coord(lat: (minLat + maxLat) / 2, lon: (minLon + maxLon) / 2) }
        func contains(_ c: Coord) -> Bool { c.lat >= minLat && c.lat <= maxLat && c.lon >= minLon && c.lon <= maxLon }
        func padded(_ f: Double) -> Bounds {
            let dLat = (maxLat - minLat) * f, dLon = (maxLon - minLon) * f
            return Bounds(minLat: minLat - dLat, minLon: minLon - dLon, maxLat: maxLat + dLat, maxLon: maxLon + dLon)
        }
    }

    static func bounds(_ coords: [Coord]) -> Bounds? {
        guard let f = coords.first else { return nil }
        var b = Bounds(minLat: f.lat, minLon: f.lon, maxLat: f.lat, maxLon: f.lon)
        for c in coords {
            b.minLat = min(b.minLat, c.lat); b.maxLat = max(b.maxLat, c.lat)
            b.minLon = min(b.minLon, c.lon); b.maxLon = max(b.maxLon, c.lon)
        }
        return b
    }
}

/// Deterministic generator so synthetic days and tests are reproducible.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func range(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * unit() }
    /// Roughly normal, mean 0, sd 1.
    mutating func gauss() -> Double { (unit() + unit() + unit() + unit() - 2) * 1.7320508 }
}
