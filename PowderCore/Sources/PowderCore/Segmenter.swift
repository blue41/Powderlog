import Foundation

/// Splits a track into runs, lift rides and idle time, and totals the day.
///
/// Everything is driven by the vertical rate of a smoothed altitude signal: sustained descent is a run,
/// sustained climb is a lift. Short blips are absorbed into their neighbours so a pause mid-run or a
/// stopped chair does not split a segment.
struct Segmenter: Sendable {
    struct Config: Sendable {
        /// Half-width in seconds of the altitude smoothing window.
        var smoothing: TimeInterval = 8
        /// Half-width in seconds over which vertical rate is measured.
        var rateWindow: TimeInterval = 10
        /// Metres per second of descent that counts as skiing.
        var descentRate = 0.35
        /// Metres per second of climb that counts as riding a lift.
        var climbRate = 0.15
        /// Ground speed below which a point is treated as standing still.
        var movingSpeed = 0.8
        /// A pause shorter than this inside a run is part of the run.
        var runPause: TimeInterval = 75
        /// A stoppage shorter than this on a lift is part of the ride.
        var liftPause: TimeInterval = 180
        /// Segments shorter than this are folded into what surrounds them.
        var minDuration: TimeInterval = 25
        var minRunVertical = 15.0
        /// Higher than the run threshold: altitude error of several metres while shuffling through a lift
        /// queue otherwise reads as a short ride.
        var minLiftVertical = 30.0
        /// Samples further apart than this are treated as a recording gap.
        var gap: TimeInterval = 120
    }

    var config = Config()

    // MARK: Signal preparation

    /// Time-windowed moving average; O(n) with a sliding window.
    static func smooth(_ values: [Double], times: [TimeInterval], halfWidth: TimeInterval) -> [Double] {
        let n = values.count
        guard n > 2, halfWidth > 0 else { return values }
        var out = [Double](repeating: 0, count: n)
        var lo = 0, hi = 0
        var sum = 0.0
        for i in 0..<n {
            while hi < n, times[hi] <= times[i] + halfWidth { sum += values[hi]; hi += 1 }
            while times[lo] < times[i] - halfWidth { sum -= values[lo]; lo += 1 }
            out[i] = sum / Double(hi - lo)
        }
        return out
    }

    /// Ground speed per point: the reported value when present, otherwise derived from position.
    static func speeds(_ pts: [TrackPoint]) -> [Double] {
        let n = pts.count
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            if pts[i].speed >= 0 { out[i] = pts[i].speed; continue }
            let a = max(0, i - 1), b = min(n - 1, i + 1)
            let dt = pts[b].t - pts[a].t
            out[i] = dt > 0 ? Geo.distance(pts[a].coord, pts[b].coord) / dt : 0
        }
        return out
    }

    /// Vertical rate in m/s at each point, measured across `±window` seconds.
    static func verticalRates(_ alt: [Double], times: [TimeInterval], window: TimeInterval) -> [Double] {
        let n = alt.count
        var out = [Double](repeating: 0, count: n)
        var lo = 0, hi = 0
        for i in 0..<n {
            while lo < i, times[lo] < times[i] - window { lo += 1 }
            if hi < i { hi = i }
            while hi + 1 < n, times[hi + 1] <= times[i] + window { hi += 1 }
            let dt = times[hi] - times[lo]
            out[i] = dt > 0 ? (alt[hi] - alt[lo]) / dt : 0
        }
        return out
    }

    // MARK: Segmentation

    private struct Span { var kind: SegmentKind; var start: Int; var end: Int }

    func segments(for pts: [TrackPoint], map: ResortMap? = nil) -> [Segment] {
        let n = pts.count
        guard n > 2 else { return [] }
        let times = pts.map(\.t)
        let alt = Segmenter.smooth(pts.map(\.alt), times: times, halfWidth: config.smoothing)
        let speed = Segmenter.smooth(Segmenter.speeds(pts), times: times, halfWidth: 3)
        let rate = Segmenter.verticalRates(alt, times: times, window: config.rateWindow)

        // 1. Label each sample.
        var labels = [SegmentKind](repeating: .idle, count: n)
        for i in 0..<n {
            if rate[i] <= -config.descentRate, speed[i] >= config.movingSpeed { labels[i] = .run }
            else if rate[i] >= config.climbRate, speed[i] >= config.movingSpeed * 0.6 { labels[i] = .lift }
            if i > 0, times[i] - times[i - 1] > config.gap { labels[i] = .idle }
        }

        // 2. Run-length encode.
        var spans: [Span] = []
        for i in 0..<n {
            if let last = spans.last, last.kind == labels[i] { spans[spans.count - 1].end = i }
            else { spans.append(Span(kind: labels[i], start: i, end: i)) }
        }

        func duration(_ s: Span) -> TimeInterval { times[s.end] - times[s.start] }
        func merged(_ list: [Span]) -> [Span] {
            var out: [Span] = []
            for s in list {
                if let last = out.last, last.kind == s.kind { out[out.count - 1].end = s.end } else { out.append(s) }
            }
            return out
        }

        // 3. Bridge short idle gaps between two pieces of the same activity.
        var changed = true
        while changed {
            changed = false
            if spans.count >= 3 {
                for i in 1..<(spans.count - 1) where spans[i].kind == .idle {
                    let a = spans[i - 1], b = spans[i + 1]
                    guard a.kind == b.kind, a.kind != .idle else { continue }
                    let limit = a.kind == .run ? config.runPause : config.liftPause
                    if duration(spans[i]) <= limit { spans[i].kind = a.kind; changed = true }
                }
            }
            spans = merged(spans)
        }

        // 4. Fold very short moving spans into idle, then bridge again.
        for i in spans.indices where spans[i].kind != .idle && duration(spans[i]) < config.minDuration {
            // A blip of the opposite activity inside a longer one takes the surrounding kind.
            if i > 0, i + 1 < spans.count, spans[i - 1].kind == spans[i + 1].kind, spans[i - 1].kind != .idle {
                spans[i].kind = spans[i - 1].kind
            } else {
                spans[i].kind = .idle
            }
        }
        spans = merged(spans)
        if spans.count >= 3 {
            for i in 1..<(spans.count - 1) where spans[i].kind == .idle {
                let a = spans[i - 1], b = spans[i + 1]
                guard a.kind == b.kind, a.kind != .idle else { continue }
                if duration(spans[i]) <= (a.kind == .run ? config.runPause : config.liftPause) { spans[i].kind = a.kind }
            }
            spans = merged(spans)
        }

        // 5. Drop moving spans that never covered meaningful vertical.
        for i in spans.indices where spans[i].kind != .idle {
            let dv = alt[spans[i].start] - alt[spans[i].end]
            if spans[i].kind == .run, dv < config.minRunVertical { spans[i].kind = .idle }
            if spans[i].kind == .lift, -dv < config.minLiftVertical { spans[i].kind = .idle }
        }
        spans = merged(spans)

        return build(spans, pts: pts, alt: alt, speed: speed, map: map)
    }

    /// Turns spans into segments with stats, numbering and, with a map, trail and lift names.
    private func build(_ spans: [Span], pts: [TrackPoint], alt: [Double], speed: [Double], map: ResortMap?) -> [Segment] {
        var out: [Segment] = []
        var runNo = 0, liftNo = 0
        for (i, s) in spans.enumerated() {
            var seg = Segment(
                id: i, kind: s.kind, start: s.start, end: s.end, startTime: pts[s.start].t, endTime: pts[s.end].t,
                stats: Segmenter.stats(pts: pts, alt: alt, speed: speed, range: s.start...s.end, kind: s.kind))
            switch s.kind {
            case .run: runNo += 1; seg.ordinal = runNo
            case .lift: liftNo += 1; seg.ordinal = liftNo
            case .idle: break
            }
            out.append(seg)
        }
        return Segmenter.named(out, pts: pts, map: map)
    }

    /// Fills in trail and lift names from a map without moving any boundaries.
    static func named(_ segments: [Segment], pts: [TrackPoint], map: ResortMap?) -> [Segment] {
        guard let map else { return segments }
        return segments.map { seg in
            var seg = seg
            guard seg.start <= seg.end, seg.end < pts.count else { return seg }
            switch seg.kind {
            case .run:
                if let t = map.matchTrail(pts[seg.start...seg.end].map(\.coord)) {
                    seg.name = t.name.isEmpty ? nil : t.name
                    seg.difficulty = t.difficulty
                }
            case .lift:
                if let l = map.matchLift(pts[seg.start...seg.end].map(\.coord)) { seg.name = l.name }
            case .idle: break
            }
            return seg
        }
    }

    /// Builds segments on boundaries another app already decided, e.g. the runs and lift rides in a Slopes file,
    /// so the imported day matches that app's logbook. Time between them becomes idle.
    func segments(for pts: [TrackPoint], boundaries: [(kind: SegmentKind, start: TimeInterval, end: TimeInterval)], map: ResortMap? = nil) -> [Segment] {
        segments(for: pts, actions: boundaries.map { SlopesFile.Action(kind: $0.kind, start: $0.start, end: $0.end) }, map: map)
    }

    /// The same, for runs and lift rides that also carry the other app's own figures. Those replace what would be
    /// measured from the track here, so the day reads as it does in that app.
    func segments(for pts: [TrackPoint], actions boundaries: [SlopesFile.Action], map: ResortMap? = nil) -> [Segment] {
        let n = pts.count
        guard n > 2 else { return [] }
        let times = pts.map(\.t)
        let alt = Segmenter.smooth(pts.map(\.alt), times: times, halfWidth: config.smoothing)
        let speed = Segmenter.smooth(Segmenter.speeds(pts), times: times, halfWidth: 3)
        /// First index whose time is at or after `t`.
        func lowerBound(_ t: TimeInterval) -> Int {
            var lo = 0, hi = n
            while lo < hi { let mid = (lo + hi) / 2; if times[mid] < t { lo = mid + 1 } else { hi = mid } }
            return lo
        }
        var spans: [Span] = []
        var recorded: [Int: SlopesFile.Action] = [:]
        var next = 0
        for b in boundaries.filter({ $0.kind != .idle }).sorted(by: { $0.start < $1.start }) {
            let start = max(next, lowerBound(b.start)), end = min(n - 1, lowerBound(b.end + 0.001) - 1)
            // An action with fewer than two fixes inside it has nothing to measure.
            guard end > start else { continue }
            if start > next { spans.append(Span(kind: .idle, start: next, end: start - 1)) }
            if !b.recorded.isEmpty { recorded[spans.count] = b }
            spans.append(Span(kind: b.kind, start: start, end: end))
            next = end + 1
        }
        if next < n { spans.append(Span(kind: .idle, start: next, end: n - 1)) }
        var out = build(spans, pts: pts, alt: alt, speed: speed, map: map)
        for (i, b) in recorded where i < out.count {
            b.recorded.apply(to: &out[i].stats, kind: out[i].kind)
            // The first fix inside a run or lift ride can come well after it began, so the clock times are the file's too.
            out[i].startTime = b.start
            out[i].endTime = b.end
        }
        return out
    }

    static func stats(pts: [TrackPoint], alt: [Double], speed: [Double], range: ClosedRange<Int>, kind: SegmentKind) -> SegmentStats {
        var s = SegmentStats()
        let a = range.lowerBound, b = range.upperBound
        s.duration = pts[b].t - pts[a].t
        s.startAlt = alt[a]; s.endAlt = alt[b]
        s.vertical = abs(alt[a] - alt[b])
        var moving: TimeInterval = 0
        var hrSum = 0.0, hrN = 0.0, hrMax = 0.0
        var cum = [Double](repeating: 0, count: b - a + 1)
        if b > a {
            for i in (a + 1)...b {
                let d = Geo.distance(pts[i - 1].coord, pts[i].coord)
                s.distance += d
                cum[i - a] = s.distance
                if speed[i] > 0.8 { moving += pts[i].t - pts[i - 1].t }
            }
        }
        for i in a...b {
            s.topSpeed = max(s.topSpeed, speed[i])
            if let h = pts[i].hr { hrSum += h; hrN += 1; hrMax = max(hrMax, h) }
        }
        s.avgSpeed = moving > 0 ? s.distance / moving : 0
        s.avgPitch = s.distance > 0 ? atan2(s.vertical, s.distance) * 180 / .pi : 0
        // Steepest pitch over any stretch of at least 60 m along the ground.
        if kind == .run, b > a {
            var lo = 0
            for hi in 1..<cum.count {
                while lo + 1 < hi, cum[hi] - cum[lo + 1] >= 60 { lo += 1 }
                let run = cum[hi] - cum[lo]
                if run >= 60 {
                    let drop = alt[a + lo] - alt[a + hi]
                    s.maxPitch = max(s.maxPitch, atan2(max(0, drop), run) * 180 / .pi)
                }
            }
            s.maxPitch = max(s.maxPitch, s.avgPitch)
        }
        if hrN > 0 { s.avgHR = hrSum / hrN; s.maxHR = hrMax }
        return s
    }

    // MARK: Day totals

    /// Rough active-energy estimate in kcal from time in each activity.
    static func calories(runTime: TimeInterval, liftTime: TimeInterval, idleTime: TimeInterval, weightKg: Double) -> Double {
        Energy.estimate(runTime: runTime, liftTime: liftTime, idleTime: idleTime, weightKg: weightKg)
    }

    /// `recorded` carries day figures from another app's file; they replace the ones measured from the track.
    static func dayStats(pts: [TrackPoint], segments: [Segment], weightKg: Double = 75, recorded: RecordedTotals? = nil) -> DayStats {
        var d = DayStats()
        guard let first = pts.first, let last = pts.last else { return d }
        d.totalTime = last.t - first.t
        var speedTime = 0.0, movingRun = 0.0
        var hrSum = 0.0, hrN = 0.0
        for s in segments {
            switch s.kind {
            case .run:
                d.runs += 1
                d.vertical += s.stats.vertical
                d.distance += s.stats.distance
                d.runTime += s.stats.duration
                d.topSpeed = max(d.topSpeed, s.stats.topSpeed)
                d.longestRun = max(d.longestRun, s.stats.distance)
                d.tallestRun = max(d.tallestRun, s.stats.vertical)
                d.maxPitch = max(d.maxPitch, s.stats.maxPitch)
                if s.stats.avgSpeed > 0 { speedTime += s.stats.distance; movingRun += s.stats.distance / s.stats.avgSpeed }
            case .lift:
                d.lifts += 1
                d.liftTime += s.stats.duration
                d.liftDistance += s.stats.distance
            case .idle:
                d.idleTime += s.stats.duration
            }
        }
        d.avgSpeed = movingRun > 0 ? speedTime / movingRun : 0
        d.maxAlt = pts.map(\.alt).max() ?? 0
        d.minAlt = pts.map(\.alt).min() ?? 0
        if let peak = recorded?.peakAltitude { d.maxAlt = peak }
        if let duration = recorded?.duration, duration > 0 {
            // The other app's recording time leaves out stretches when it was stopped, so resting time follows from it.
            d.totalTime = duration
            d.idleTime = max(0, duration - d.runTime - d.liftTime)
        }
        for p in pts { if let h = p.hr { hrSum += h; hrN += 1; d.maxHR = max(d.maxHR ?? 0, h) } }
        if hrN > 0 { d.avgHR = hrSum / hrN }
        d.calories = calories(runTime: d.runTime, liftTime: d.liftTime, idleTime: d.idleTime, weightKg: weightKg)
        return d
    }

    /// Thins a track for outlines, thumbnails and heatmaps by keeping points a minimum distance apart,
    /// widening that distance until at most `target` remain. Spatial thinning keeps the shape of every lap,
    /// which taking every n-th sample does not.
    static func outline(_ pts: [TrackPoint], target: Int = 700) -> [Coord] {
        guard pts.count > target else { return pts.map(\.coord) }
        var spacing = 12.0
        while true {
            var out = [pts[0].coord]
            for p in pts.dropFirst() where Geo.distance(out[out.count - 1], p.coord) >= spacing { out.append(p.coord) }
            if out.count <= target { return out }
            spacing *= 1.5
        }
    }

    /// Builds a complete recording from raw points.
    func recording(
        from pts: [TrackPoint], sport: Sport = .ski, resortID: String? = nil, resortName: String? = nil, map: ResortMap? = nil,
        source: String = "recorded", weightKg: Double = 75, id: UUID = UUID()
    ) -> Recording {
        let segs = segments(for: pts, map: map)
        let start = pts.first?.date ?? Date()
        return Recording(
            id: id, start: start, end: pts.last?.date ?? start, sport: sport, resortID: resortID, resortName: resortName,
            stats: Segmenter.dayStats(pts: pts, segments: segs, weightKg: weightKg), segments: segs, pointCount: pts.count,
            source: source, bounds: Geo.bounds(pts.map(\.coord)), outline: Segmenter.outline(pts))
    }
}

extension Segmenter {
    /// What the rider is doing at this moment, for a live status line. Segments are worked out over the whole
    /// track and only settle some seconds after a change, so on their own they can still say "on a run" after the
    /// rider has stopped, or "idle" once they are moving again. The latest fix decides whether they are moving at
    /// all; the settled segment says what kind of moving it is; and when that is still idle, a clear drop or climb
    /// over the last `window` seconds does.
    static func liveKind(_ pts: [TrackPoint], settled: SegmentKind, config: Config = Config(), window: TimeInterval = 12) -> SegmentKind {
        guard let last = pts.last else { return .idle }
        let recent = Array(pts.suffix(40).drop { $0.t < last.t - window })
        guard liveSpeed(pts) >= config.movingSpeed else { return .idle }
        if settled != .idle { return settled }
        guard let first = recent.first, last.t - first.t >= window / 2 else { return .idle }
        // Twice the usual thresholds: this is a handful of raw fixes, not a smoothed track.
        let rate = (last.alt - first.alt) / (last.t - first.t)
        if rate <= -config.descentRate * 2 { return .run }
        if rate >= config.climbRate * 2 { return .lift }
        return .idle
    }

    /// Speed at the latest fix in m/s: the source's own figure, or, when it gave none, worked out from the last two
    /// positions. The live screen shows this number and `liveKind` judges by it, so the two cannot disagree.
    static func liveSpeed(_ pts: [TrackPoint]) -> Double { max(0, speeds(Array(pts.suffix(2))).last ?? 0) }

    /// Carries trail and lift names over from an earlier pass on the same track to segments the new pass left
    /// unnamed. Matching a half-finished run to the map can find its trail and then, a few fixes later, fall just
    /// short of the votes it needs; a name the rider has already been shown should not disappear when that happens.
    /// A name the new pass did find always wins.
    static func keepingNames(from earlier: [Segment], in fresh: [Segment]) -> [Segment] {
        let named = earlier.filter { $0.kind != .idle && $0.name != nil }
        guard !named.isEmpty else { return fresh }
        return fresh.map { seg in
            guard seg.kind != .idle, seg.name == nil else { return seg }
            var best: (overlap: TimeInterval, from: Segment)?
            for old in named where old.kind == seg.kind {
                let overlap = min(old.endTime, seg.endTime) - max(old.startTime, seg.startTime)
                let shorter = min(old.endTime - old.startTime, seg.endTime - seg.startTime)
                if shorter > 0, overlap >= shorter / 2, overlap > (best?.overlap ?? 0) { best = (overlap, old) }
            }
            guard let best else { return seg }
            var seg = seg
            seg.name = best.from.name
            seg.difficulty = best.from.difficulty
            return seg
        }
    }
}
