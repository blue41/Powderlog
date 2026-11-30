import Foundation

/// Produces a believable day of skiing on a resort map: ride a lift, pick a trail from the top, ski it
/// with turns and the odd stop, repeat. Used for the demo mode, sample seasons and tests.
struct SkiDaySimulator {
    struct Options {
        /// Seconds between samples.
        var interval: TimeInterval = 2
        /// How long the day lasts on the hill, in seconds.
        var length: TimeInterval = 4.5 * 3600
        /// 0 = cruising beginner, 1 = charging expert. Shifts trail choice and speed.
        var skill = 0.6
        var lunch = true
        var heartRate = true
        /// Standard deviation of the horizontal GPS error, metres.
        var gpsNoise = 1.6
        var altNoise = 1.2
    }

    var map: ResortMap
    var options = Options()
    private var rng: SeededRandom

    init(map: ResortMap, seed: UInt64, options: Options = Options()) {
        var m = map
        m.orient()
        self.map = m
        self.options = options
        rng = SeededRandom(seed: seed)
    }

    /// A path with elevations and the cumulative distance at each vertex.
    private struct Path {
        var coords: [Coord]
        var elevs: [Double]
        var cum: [Double]

        init(coords: [Coord], elevs: [Double]) {
            self.coords = coords; self.elevs = elevs
            var c = [0.0]
            for i in 1..<max(1, coords.count) { c.append(c[i - 1] + Geo.distance(coords[i - 1], coords[i])) }
            cum = c
        }

        var length: Double { cum.last ?? 0 }

        func at(_ d: Double) -> (Coord, Double, Double) {
            guard coords.count > 1 else { return (coords[0], elevs.first ?? 0, 0) }
            let dd = max(0, min(length, d))
            var i = 1
            while i < cum.count - 1, cum[i] < dd { i += 1 }
            let span = cum[i] - cum[i - 1]
            let f = span > 0 ? (dd - cum[i - 1]) / span : 0
            let c = Geo.lerp(coords[i - 1], coords[i], f)
            let e = elevs[i - 1] + (elevs[i] - elevs[i - 1]) * f
            return (c, e, Geo.bearing(coords[i - 1], coords[i]))
        }
    }

    private func speedFor(_ d: Difficulty) -> Double {
        // Typical cruising speed in m/s for a mid-level rider, scaled by skill below.
        switch d {
        case .novice: 6
        case .easy: 9
        case .intermediate: 12.5
        case .advanced: 13.5
        case .expert, .freeride: 11
        case .unknown: 10
        }
    }

    private func liftSpeed(_ kind: String) -> Double {
        switch kind {
        case "gondola", "cable_car", "mixed_lift": 5.5
        case "chair_lift": 4.2
        case "magic_carpet", "rope_tow": 1.2
        default: 2.8
        }
    }

    /// Generates the day. `start` is when the rider clicks in at the bottom of the first lift.
    mutating func generate(start: Date) -> [TrackPoint] {
        let lifts = map.lifts.filter { $0.coords.count > 1 && $0.elevs.count == $0.coords.count && $0.vertical > 40 }
        let trails = map.trails.filter { $0.coords.count > 1 && $0.elevs.count == $0.coords.count && $0.vertical > 20 }
        guard !lifts.isEmpty, !trails.isEmpty else { return [] }

        var pts: [TrackPoint] = []
        var t = start.timeIntervalSinceReferenceDate
        let endT = t + options.length
        let dt = options.interval
        var hr = 95.0
        var hadLunch = !options.lunch
        // Start on one of the bigger lifts.
        let ranked = lifts.sorted { $0.vertical > $1.vertical }
        var lift = ranked[Int(rng.next() % UInt64(max(1, min(3, ranked.count))))]
        var pos = lift.coords[0]
        var alt = lift.elevs[0]

        func emit(_ c: Coord, _ a: Double, _ v: Double, effort: Double, _ rng: inout SeededRandom, _ pts: inout [TrackPoint], _ hr: inout Double, _ t: TimeInterval) {
            let target = 82 + effort * 110
            hr += (target - hr) * 0.04 + rng.gauss() * 0.8
            let noisy = Geo.offset(c, metres: abs(rng.gauss()) * options.gpsNoise, bearing: rng.range(0, 360))
            pts.append(TrackPoint(
                t: t, lat: noisy.lat, lon: noisy.lon, alt: a + rng.gauss() * options.altNoise,
                speed: max(0, v + rng.gauss() * 0.25), hr: options.heartRate ? hr.rounded() : nil))
        }

        func stand(_ seconds: TimeInterval, effort: Double = 0.1) {
            var left = seconds
            while left > 0 {
                emit(pos, alt, 0, effort: effort, &rng, &pts, &hr, t)
                t += dt; left -= dt
            }
        }

        /// Moves along a path at a speed chosen per step by `speed(distance so far, bearing)`.
        func travel(_ path: Path, effort: Double, wiggle: Double, speed: (Double) -> Double) {
            var d = 0.0
            var phase = rng.range(0, 6.28)
            while d < path.length {
                let v = max(0.4, speed(d))
                let (c, e, brg) = path.at(d)
                phase += dt * 0.9
                let side = sin(phase) * wiggle
                pos = side == 0 ? c : Geo.offset(c, metres: abs(side), bearing: brg + (side > 0 ? 90 : -90))
                alt = e
                emit(pos, alt, v * (wiggle > 0 ? 1.08 : 1), effort: effort, &rng, &pts, &hr, t)
                t += dt
                d += v * dt
            }
            let (c, e, _) = path.at(path.length)
            pos = c; alt = e
        }

        while t < endT {
            // Ride the lift.
            stand(rng.range(30, 150))  // queue
            let lv = liftSpeed(lift.kind)
            let stopAt = rng.unit() < 0.15 ? rng.range(0.2, 0.8) * lift.length : -1
            var stopped = false
            let liftPath = Path(coords: lift.coords, elevs: lift.elevs)
            travel(liftPath, effort: 0.05, wiggle: 0) { d in
                if stopAt > 0, !stopped, d >= stopAt { stopped = true; return 0.4 }
                return lv
            }
            stand(rng.range(15, 50))  // strap in, look around

            // Ski down, linking trails, until we reach the bottom of some lift.
            var hops = 0
            var done = false
            var lastTrail = ""
            while !done, hops < 8 {
                hops += 1
                let here = pos
                let hereAlt = alt
                // Trails passing near where we are that still drop from here; they can be joined part-way down.
                var choices: [(trail: Trail, from: Int, dist: Double, drop: Double)] = []
                for tr in trails where tr.id != lastTrail {
                    var k = 0
                    var best = Double.infinity
                    for (i, c) in tr.coords.enumerated() {
                        let d = Geo.distance(here, c)
                        if d < best { best = d; k = i }
                    }
                    guard best < 220, k < tr.coords.count - 1 else { continue }
                    let drop = tr.elevs[k] - tr.elevs[tr.elevs.count - 1]
                    if drop > 15, tr.elevs[k] <= hereAlt + 35 { choices.append((tr, k, best, drop)) }
                }
                guard !choices.isEmpty else { break }
                // Prefer trails that suit the rider's skill, are close, and go somewhere.
                let want = 1 + options.skill * 3.2
                let weights = choices.map { c -> Double in
                    let fit = 1 / (1 + abs(Double(c.trail.difficulty.rank) - want))
                    return fit * fit / (1 + c.dist / 100) * (0.3 + c.drop / 100)
                }
                var pick = rng.unit() * weights.reduce(0, +)
                var chosen = choices[0]
                for (i, w) in weights.enumerated() { pick -= w; if pick <= 0 { chosen = choices[i]; break } }
                lastTrail = chosen.trail.id
                let coords = Array(chosen.trail.coords[chosen.from...])
                let elevs = Array(chosen.trail.elevs[chosen.from...])

                // Traverse to the trail, then ski it.
                if Geo.distance(here, coords[0]) > 12 {
                    travel(Path(coords: [here, coords[0]], elevs: [hereAlt, min(hereAlt, elevs[0])]), effort: 0.3, wiggle: 0) { _ in 3.5 }
                }
                let base = speedFor(chosen.trail.difficulty) * (0.62 + options.skill * 0.5) * rng.range(0.9, 1.1)
                let path = Path(coords: Geo.densify(coords, step: 25), elevs: SkiDaySimulator.densifyElevs(coords, elevs, step: 25))
                let effort = 0.45 + Double(chosen.trail.difficulty.rank) * 0.1
                var burst = rng.range(0, 6.28)
                travel(path, effort: effort, wiggle: chosen.trail.difficulty.rank >= 3 ? 5 : 8) { d in
                    burst += 0.13
                    let ramp = min(1, 0.35 + d / 90) * min(1, 0.4 + (path.length - d) / 70)
                    return base * ramp * (1 + 0.16 * sin(burst))
                }
                // Catch your breath now and then.
                if rng.unit() < 0.3 { stand(rng.range(15, 55), effort: 0.35) }

                // Did we arrive at a lift? Bigger lifts are more tempting than the beginner tow.
                let near = lifts.filter { Geo.distance(pos, $0.coords[0]) < 200 }
                if !near.isEmpty {
                    let w = near.map { pow($0.vertical, 1.5) }
                    var p = rng.unit() * w.reduce(0, +)
                    var next = near[0]
                    for (i, x) in w.enumerated() { p -= x; if p <= 0 { next = near[i]; break } }
                    travel(Path(coords: [pos, next.coords[0]], elevs: [alt, next.elevs[0]]), effort: 0.25, wiggle: 0) { _ in 2.5 }
                    lift = next
                    done = true
                }
            }
            if !done {
                // Ran out of trail away from any lift: skate to one that is close and worth riding.
                let next = lifts.max(by: { $0.vertical / (300 + Geo.distance(pos, $0.coords[0])) < $1.vertical / (300 + Geo.distance(pos, $1.coords[0])) })!
                travel(Path(coords: [pos, next.coords[0]], elevs: [alt, next.elevs[0]]), effort: 0.4, wiggle: 0) { _ in 4 }
                lift = next
            }

            if !hadLunch, t - start.timeIntervalSinceReferenceDate > options.length * 0.48 {
                hadLunch = true
                stand(rng.range(25, 45) * 60, effort: 0)
            }
        }
        return pts
    }

    static func densifyElevs(_ coords: [Coord], _ elevs: [Double], step: Double) -> [Double] {
        guard coords.count > 1 else { return elevs }
        var out = [elevs[0]]
        for i in 1..<coords.count {
            let d = Geo.distance(coords[i - 1], coords[i])
            let n = max(1, Int((d / step).rounded(.up)))
            for k in 1...n { out.append(elevs[i - 1] + (elevs[i] - elevs[i - 1]) * Double(k) / Double(n)) }
        }
        return out
    }

    /// A small made-up hill for tests and for when no real resort data is bundled: three lifts, six trails.
    static func testHill(origin: Coord = Coord(lat: 46.5, lon: 7.9), base: Double = 1500) -> ResortMap {
        var map = ResortMap(attribution: "Synthetic terrain")
        func line(from: Coord, bearing: Double, length: Double, startAlt: Double, endAlt: Double, bend: Double, n: Int = 14) -> ([Coord], [Double]) {
            var cs: [Coord] = [], es: [Double] = []
            for i in 0...n {
                let f = Double(i) / Double(n)
                let along = Geo.offset(from, metres: length * f, bearing: bearing)
                let c = Geo.offset(along, metres: abs(sin(f * .pi) * bend), bearing: bearing + (bend >= 0 ? 90 : -90))
                cs.append(c); es.append(startAlt + (endAlt - startAlt) * f)
            }
            return (cs, es)
        }
        let specs: [(String, Double, Double, Double)] = [("Sunrise Chair", 0, 1400, 420), ("Ridge Express", 35, 1900, 610), ("Meadow Tow", 320, 500, 90)]
        for (i, (name, brg, len, vert)) in specs.enumerated() {
            let (c, e) = line(from: origin, bearing: brg, length: len, startAlt: base, endAlt: base + vert, bend: 0, n: 6)
            map.lifts.append(Lift(id: "L\(i)", name: name, kind: i == 2 ? "rope_tow" : "chair_lift", coords: c, elevs: e, occupancy: 4))
            let top = c.last!
            let trails: [(String, Difficulty, Double)] = i == 0
                ? [("Morning Glory", .easy, 260), ("Larch Alley", .intermediate, -220)]
                : i == 1 ? [("Skyline", .intermediate, 340), ("The Chute", .expert, -120), ("Long Way Home", .easy, 620)] : [("Snowflake", .novice, 60)]
            for (j, (tn, diff, bend)) in trails.enumerated() {
                let back = (brg + 180).truncatingRemainder(dividingBy: 360)
                let (tc, te) = line(from: top, bearing: back, length: len, startAlt: base + vert, endAlt: base, bend: bend)
                map.trails.append(Trail(id: "T\(i)\(j)", name: tn, difficulty: diff, coords: tc, elevs: te, groomed: diff != .expert))
            }
        }
        return map
    }
}
