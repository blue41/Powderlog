import XCTest

@testable import PowderCore

final class FitnessTests: XCTestCase {
    func day(heartRate: Bool) -> ([TrackPoint], Recording) {
        var sim = SkiDaySimulator(map: SkiDaySimulator.testHill(), seed: 3, options: .init(interval: 2, length: 2 * 3600, skill: 0.6, lunch: false, heartRate: heartRate))
        let pts = sim.generate(start: Date(timeIntervalSinceReferenceDate: 800_000_000))
        return (pts, Segmenter().recording(from: pts))
    }

    func testMergeInterpolatesBetweenSamples() {
        let pts = (0..<11).map { TrackPoint(t: Double($0) * 10, lat: 46, lon: 7, alt: 1000) }
        let (out, matched) = HeartRate.merge([HeartSample(t: 0, bpm: 100), HeartSample(t: 100, bpm: 150)], into: pts, maxGap: 120)
        XCTAssertEqual(matched, 11)
        XCTAssertEqual(out[0].hr, 100)
        XCTAssertEqual(out[5].hr ?? 0, 125, accuracy: 0.1)
        XCTAssertEqual(out[10].hr, 150)
    }

    func testMergeCanLeaveLiveReadingsAlone() {
        // The watch sent a reading with most points while recording, but the link dropped for points 20-24.
        // Health on the phone has only two samples so far.
        var pts = (0..<61).map { TrackPoint(t: Double($0) * 10, lat: 46, lon: 7, alt: 1000, hr: 120 + Double($0)) }
        for i in 20...24 { pts[i].hr = nil }
        let synced = [HeartSample(t: 0, bpm: 100), HeartSample(t: 210, bpm: 90), HeartSample(t: 230, bpm: 94)]

        let (plain, _) = HeartRate.merge(synced, into: pts, maxGap: 90)
        XCTAssertNil(plain[40].hr, "a plain merge of a partial sync wipes what was recorded live")
        XCTAssertEqual(plain[3].hr, 100, "and flattens what it does not wipe")

        let (kept, filled) = HeartRate.merge(synced, into: pts, maxGap: 90, preferExisting: true)
        XCTAssertEqual(kept[3].hr, 123, "a live reading is never replaced")
        XCTAssertEqual(kept[40].hr, 160)
        XCTAssertEqual(kept[22].hr ?? 0, 92, accuracy: 0.1, "the gap is filled from Health")
        XCTAssertEqual(filled, 5, "only the gap counts as filled")
        XCTAssertEqual(HeartRate.coverage(kept), 1, accuracy: 0.001)

        let (untouched, none) = HeartRate.merge([HeartSample(t: 0, bpm: 100)], into: kept, maxGap: 90, preferExisting: true)
        XCTAssertEqual(untouched, kept)
        XCTAssertEqual(none, 0)
    }

    func testMergeLeavesLongGapsEmptyAndDropsNonsense() {
        let pts = (0..<61).map { TrackPoint(t: Double($0) * 10, lat: 46, lon: 7, alt: 1000) }
        let samples = [HeartSample(t: 0, bpm: 110), HeartSample(t: 20, bpm: 0), HeartSample(t: 600, bpm: 130), HeartSample(t: 300, bpm: 400)]
        let (out, matched) = HeartRate.merge(samples, into: pts, maxGap: 90)
        XCTAssertEqual(out[0].hr, 110)
        XCTAssertEqual(out[4].hr, 110, "within half the gap of the earlier sample")
        XCTAssertNil(out[30].hr, "five minutes from any valid sample")
        XCTAssertEqual(out[60].hr, 130)
        XCTAssertLessThan(matched, 20)
    }

    func testMergeReplacesEarlierValues() {
        let pts = [TrackPoint(t: 0, lat: 46, lon: 7, alt: 1000, hr: 99), TrackPoint(t: 500, lat: 46, lon: 7, alt: 1000, hr: 99)]
        let (out, _) = HeartRate.merge([HeartSample(t: 0, bpm: 120)], into: pts)
        XCTAssertEqual(out[0].hr, 120)
        XCTAssertNil(out[1].hr)
    }

    func testZonesUseTheRidersMaximum() {
        let pts = (0..<101).map { TrackPoint(t: Double($0) * 10, lat: 46, lon: 7, alt: 1000, hr: 150) }
        XCTAssertEqual(HeartRate.zones(points: pts, maxHR: 200)[2], 1000, "150 of 200 is zone 3")
        XCTAssertEqual(HeartRate.zones(points: pts, maxHR: 160)[4], 1000, "150 of 160 is zone 5")
        XCTAssertEqual(BodyProfile(age: 40).maxHR, 180)
        XCTAssertEqual(BodyProfile(age: 40, measuredMaxHR: 192).maxHR, 192)
        XCTAssertEqual(BodyProfile().maxHR, 185)
    }

    func testHeartRateEnergyIsPlausibleAndNeedsAge() {
        // Published check: a 75 kg, 35-year-old man at 150 bpm burns roughly 14 kcal a minute in total.
        XCTAssertEqual(Energy.grossPerMinute(bpm: 150, weightKg: 75, age: 35, sex: .male), 14.7, accuracy: 0.5)
        XCTAssertLessThan(Energy.grossPerMinute(bpm: 150, weightKg: 75, age: 35, sex: .female), 14)
        let (pts, rec) = day(heartRate: true)
        XCTAssertNil(Energy.fromHeartRate(points: pts, segments: rec.segments, profile: BodyProfile(weightKg: 75)))
        let kcal = Energy.fromHeartRate(points: pts, segments: rec.segments, profile: BodyProfile(weightKg: 75, age: 35, sex: .male))
        XCTAssertEqual(kcal ?? 0, 700, accuracy: 450, "two hours of skiing")
        let (bare, bareRec) = day(heartRate: false)
        XCTAssertNil(Energy.fromHeartRate(points: bare, segments: bareRec.segments, profile: BodyProfile(age: 35)))
    }

    func testRestatPrefersMeasuredThenHeartRateThenEstimate() {
        let (pts, base) = day(heartRate: true)
        let profile = BodyProfile(weightKg: 80, age: 30, sex: .female)

        var rec = base
        rec.healthEnergy = 512
        Segmenter.restat(&rec, points: pts, profile: profile)
        XCTAssertEqual(rec.energySource, .health)
        XCTAssertEqual(rec.stats.calories, 512)
        XCTAssertEqual(rec.zoneSeconds?.count, 5)
        XCTAssertEqual(rec.zoneSeconds?.reduce(0, +) ?? 0, rec.stats.totalTime, accuracy: 60)

        rec.healthEnergy = nil
        Segmenter.restat(&rec, points: pts, profile: profile)
        XCTAssertEqual(rec.energySource, .heartRate)

        let (bare, bareBase) = day(heartRate: false)
        var plain = bareBase
        plain.heartSource = "health"
        Segmenter.restat(&plain, points: bare, profile: profile)
        XCTAssertEqual(plain.energySource, .estimate)
        XCTAssertNil(plain.zoneSeconds)
        XCTAssertNil(plain.heartSource, "no heart rate left, so no source to claim")
        XCTAssertEqual(
            plain.stats.calories, Energy.estimate(runTime: plain.stats.runTime, liftTime: plain.stats.liftTime, idleTime: plain.stats.idleTime, weightKg: 80), accuracy: 0.01)
    }

    func testRestatKeepsHealthLinksAcrossARematch() {
        let (pts, base) = day(heartRate: false)
        var rec = base
        let workout = UUID()
        rec.healthWorkoutID = workout
        rec.healthEnergy = 430
        rec.segments = Segmenter().segments(for: pts, map: SkiDaySimulator.testHill())
        Segmenter.restat(&rec, points: pts, profile: BodyProfile())
        XCTAssertEqual(rec.healthWorkoutID, workout)
        XCTAssertEqual(rec.stats.calories, 430)
    }

    func testEnergySplitAddsUp() {
        let (_, rec) = day(heartRate: false)
        let parts = Energy.split(total: 640, segments: rec.segments)
        XCTAssertEqual(parts.count, rec.segments.count)
        XCTAssertEqual(parts.reduce(0, +), 640, accuracy: 0.001)
        let run = rec.segments.firstIndex { $0.kind == .run }!, lift = rec.segments.firstIndex { $0.kind == .lift }!
        XCTAssertGreaterThan(parts[run] / rec.segments[run].stats.duration, parts[lift] / rec.segments[lift].stats.duration)
    }

    /// A logbook written before the Health fields existed must still open; a failure here would empty the user's logbook.
    func testDaysStoredBeforeHealthFieldsStillDecode() throws {
        let (_, rec) = day(heartRate: true)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode([rec])) as? [[String: Any]])
        for key in ["healthWorkoutID", "healthSavedAt", "healthImportedFrom", "healthSourceName", "healthEnergy", "energySource", "heartSource", "zoneSeconds", "healthCheckedAt"] {
            json[0].removeValue(forKey: key)
        }
        let old = try JSONDecoder().decode([Recording].self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old.count, 1)
        XCTAssertEqual(old[0].stats.runs, rec.stats.runs)
        XCTAssertNil(old[0].healthWorkoutID)
        XCTAssertNil(old[0].energySource)

        var linked = rec
        linked.healthWorkoutID = UUID(); linked.energySource = .health; linked.zoneSeconds = [1, 2, 3, 4, 5]
        XCTAssertEqual(try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(linked)), linked)
    }
}
