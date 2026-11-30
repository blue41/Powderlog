import Foundation

/// One heart-rate reading from a watch, a strap or a file.
struct HeartSample: Hashable, Sendable {
    var t: TimeInterval
    var bpm: Double
}

/// What the energy and heart-rate maths needs to know about the rider.
struct BodyProfile: Codable, Hashable, Sendable {
    enum Sex: String, Codable, Sendable { case female, male, other }

    var weightKg: Double = 75
    var age: Int?
    var sex: Sex?
    var restingHR: Double?
    /// Set when the rider knows their real maximum; otherwise it is estimated from age.
    var measuredMaxHR: Double?

    /// Tanaka's estimate (208 − 0.7 × age) when no measured value is known, and 185 with no age either.
    var maxHR: Double { measuredMaxHR ?? age.map { 208 - 0.7 * Double($0) } ?? 185 }
}

enum HeartRate {
    /// Fills in heart rate on track points from separately recorded samples, interpolating between neighbours.
    /// A point further than `maxGap` seconds from the nearest sample on either side is left without a value.
    ///
    /// With `preferExisting`, a point that already has a value keeps it and the samples only fill the gaps. That is for
    /// a day whose heart rate came live from the watch, a reading every few seconds: Health on the phone holds only
    /// part of the same data until the watch has finished syncing, and must not thin out or flatten what is there.
    /// `matched` then counts only the points the samples filled.
    static func merge(_ samples: [HeartSample], into pts: [TrackPoint], maxGap: TimeInterval = 90, preferExisting: Bool = false) -> (points: [TrackPoint], matched: Int) {
        let s = samples.filter { $0.bpm > 20 && $0.bpm < 250 }.sorted { $0.t < $1.t }
        var out = pts
        var matched = 0
        var j = 0
        for i in out.indices {
            let t = out[i].t
            while j < s.count, s[j].t < t { j += 1 }
            if preferExisting, out[i].hr != nil { continue }
            // s[j-1] is the last sample before t, s[j] the first at or after it.
            let before = j > 0 ? s[j - 1] : nil
            let after = j < s.count ? s[j] : nil
            var value: Double?
            switch (before, after) {
            case let (b?, a?) where t - b.t <= maxGap && a.t - t <= maxGap:
                let span = a.t - b.t
                value = span > 0 ? b.bpm + (a.bpm - b.bpm) * (t - b.t) / span : a.bpm
            case let (b?, a?):
                if a.t - t <= maxGap / 2 { value = a.bpm } else if t - b.t <= maxGap / 2 { value = b.bpm }
            case let (b?, nil) where t - b.t <= maxGap / 2: value = b.bpm
            case let (nil, a?) where a.t - t <= maxGap / 2: value = a.bpm
            default: break
            }
            out[i].hr = value.map { ($0 * 10).rounded() / 10 }
            if value != nil { matched += 1 }
        }
        return (out, matched)
    }

    /// Share of the recording's time that has a heart-rate value, 0…1.
    static func coverage(_ pts: [TrackPoint]) -> Double {
        guard pts.count > 1 else { return 0 }
        var covered = 0.0, total = 0.0
        for i in 1..<pts.count {
            let dt = min(30, pts[i].t - pts[i - 1].t)
            total += dt
            if pts[i].hr != nil { covered += dt }
        }
        return total > 0 ? covered / total : 0
    }

    /// Lower bound of each of the five zones in beats per minute: 50, 60, 70, 80 and 90 % of maximum.
    static func zoneFloors(maxHR: Double) -> [Double] { [0.5, 0.6, 0.7, 0.8, 0.9].map { ($0 * maxHR).rounded() } }

    /// Seconds spent in each of five zones. Anything under 60 % of maximum counts as zone 1.
    static func zones(points: [TrackPoint], maxHR: Double) -> [Double] {
        var zones = [Double](repeating: 0, count: 5)
        guard points.count > 1, maxHR > 0 else { return zones }
        for i in 1..<points.count {
            guard let h = points[i].hr else { continue }
            let dt = min(30, points[i].t - points[i - 1].t)
            let f = h / maxHR
            zones[f < 0.6 ? 0 : f < 0.7 ? 1 : f < 0.8 ? 2 : f < 0.9 ? 3 : 4] += dt
        }
        return zones
    }
}

enum Energy {
    /// Where a day's energy figure came from, most trustworthy last.
    enum Source: String, Codable, Sendable {
        /// Time on runs, lifts and breaks multiplied by typical effort for each.
        case estimate
        /// Worked out from recorded heart rate, weight, age and sex.
        case heartRate
        /// Active energy measured by a watch or another device and read from Apple Health.
        case health
    }

    /// Effort above resting, in METs, for each kind of time on the hill.
    static func activeMET(_ kind: SegmentKind) -> Double {
        switch kind {
        case .run: 5.0
        case .lift: 0.5
        case .idle: 0.8
        }
    }

    /// Active kilocalories from time alone. Resting burn is left out so the figure matches what Apple Health calls active energy.
    static func estimate(runTime: TimeInterval, liftTime: TimeInterval, idleTime: TimeInterval, weightKg: Double) -> Double {
        weightKg * (activeMET(.run) * runTime + activeMET(.lift) * liftTime + activeMET(.idle) * idleTime) / 3600
    }

    /// Total kilocalories a minute at a heart rate, from Keytel et al. (2005). Averages the two published equations when sex is unknown.
    static func grossPerMinute(bpm: Double, weightKg: Double, age: Double, sex: BodyProfile.Sex?) -> Double {
        let male = (-55.0969 + 0.6309 * bpm + 0.1988 * weightKg + 0.2017 * age) / 4.184
        let female = (-20.4022 + 0.4472 * bpm - 0.1263 * weightKg + 0.074 * age) / 4.184
        switch sex {
        case .male: return male
        case .female: return female
        default: return (male + female) / 2
        }
    }

    /// Active kilocalories from heart rate, or nil when age is unknown or heart rate covers under half the day.
    /// Time without a heart-rate value falls back to the time-based estimate for whatever the rider was doing.
    static func fromHeartRate(points: [TrackPoint], segments: [Segment], profile: BodyProfile) -> Double? {
        guard let age = profile.age, points.count > 1, HeartRate.coverage(points) >= 0.5 else { return nil }
        var kindAt = [SegmentKind](repeating: .idle, count: points.count)
        for s in segments where s.start < points.count { for i in s.start...min(s.end, points.count - 1) { kindAt[i] = s.kind } }
        // The equation is fitted to exercise; below about 90 bpm it stops meaning much, so quiet time uses the estimate.
        let restingPerMinute = profile.weightKg / 60
        var total = 0.0
        for i in 1..<points.count {
            let minutes = min(30, points[i].t - points[i - 1].t) / 60
            if let h = points[i].hr, h >= 90 {
                total += max(0, grossPerMinute(bpm: h, weightKg: profile.weightKg, age: Double(age), sex: profile.sex) - restingPerMinute) * minutes
            } else {
                total += profile.weightKg * activeMET(kindAt[i]) * minutes / 60
            }
        }
        return total
    }

    /// Splits a day's total across its segments in proportion to time and typical effort, so the parts add up to the whole.
    static func split(total: Double, segments: [Segment]) -> [Double] {
        let weights = segments.map { activeMET($0.kind) * max(0, $0.stats.duration) }
        let sum = weights.reduce(0, +)
        guard sum > 0 else { return segments.map { _ in 0 } }
        return weights.map { total * $0 / sum }
    }
}

extension Segmenter {
    /// The one place a day's stats are rebuilt, so heart-rate and Health-derived values survive every recompute.
    /// Call after segments or points change, after the profile changes, and after reading from Health.
    static func restat(_ rec: inout Recording, points: [TrackPoint], profile: BodyProfile) {
        rec.stats = dayStats(pts: points, segments: rec.segments, weightKg: profile.weightKg, recorded: rec.recordedTotals)
        let hasHeart = rec.stats.avgHR != nil
        rec.zoneSeconds = hasHeart ? HeartRate.zones(points: points, maxHR: profile.maxHR) : nil
        if !hasHeart { rec.heartSource = nil }
        if let measured = rec.healthEnergy, measured > 0 {
            rec.stats.calories = measured
            rec.energySource = .health
        } else if let fromHeart = Energy.fromHeartRate(points: points, segments: rec.segments, profile: profile) {
            rec.stats.calories = fromHeart
            rec.energySource = .heartRate
        } else {
            rec.energySource = .estimate
        }
    }
}
