import XCTest

@testable import PowderCore

final class GeoTests: XCTestCase {
    func testDistanceOneDegreeOfLatitude() {
        XCTAssertEqual(Geo.distance(Coord(lat: 0, lon: 0), Coord(lat: 1, lon: 0)), 111_195, accuracy: 50)
    }

    func testOffsetRoundTrip() {
        let a = Coord(lat: 49.4, lon: -123.2)
        let b = Geo.offset(a, metres: 500, bearing: 70)
        XCTAssertEqual(Geo.distance(a, b), 500, accuracy: 1)
        XCTAssertEqual(Geo.bearing(a, b), 70, accuracy: 0.5)
    }

    func testDistanceToSegment() {
        let a = Coord(lat: 46, lon: 7), b = Geo.offset(a, metres: 1000, bearing: 90)
        let p = Geo.offset(Geo.offset(a, metres: 400, bearing: 90), metres: 30, bearing: 0)
        XCTAssertEqual(Geo.distanceToSegment(p, a, b), 30, accuracy: 0.5)
    }

    func testSeasonBoundaries() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let dec = cal.date(from: DateComponents(year: 2025, month: 12, day: 20))!
        let mar = cal.date(from: DateComponents(year: 2026, month: 3, day: 3))!
        let aug = cal.date(from: DateComponents(year: 2026, month: 8, day: 3))!
        XCTAssertEqual(Season(containing: dec, calendar: cal), Season(containing: mar, calendar: cal))
        XCTAssertEqual(Season(containing: mar, calendar: cal).label, "2025/26")
        XCTAssertEqual(Season(containing: aug, calendar: cal).startYear, 2026)
    }
}

final class SegmenterTests: XCTestCase {
    /// Three laps of a 300 m vertical lift and run, hand-built so the expected answer is exact.
    func handBuiltDay() -> [TrackPoint] {
        var pts: [TrackPoint] = []
        var t = 0.0
        let bottom = Coord(lat: 46.5, lon: 7.9)
        let top = Geo.offset(bottom, metres: 1200, bearing: 10)
        func stand(_ c: Coord, _ alt: Double, _ secs: Double) {
            for _ in stride(from: 0, to: secs, by: 2) { pts.append(TrackPoint(t: t, lat: c.lat, lon: c.lon, alt: alt, speed: 0)); t += 2 }
        }
        func move(_ a: Coord, _ b: Coord, _ altA: Double, _ altB: Double, speed: Double, pauseAt: Double? = nil) {
            let total = Geo.distance(a, b)
            var d = 0.0
            var paused = false
            while d < total {
                let f = d / total
                let c = Geo.lerp(a, b, f)
                pts.append(TrackPoint(t: t, lat: c.lat, lon: c.lon, alt: altA + (altB - altA) * f, speed: speed))
                t += 2; d += speed * 2
                if let p = pauseAt, !paused, f > p { paused = true; stand(c, altA + (altB - altA) * f, 40) }
            }
        }
        stand(bottom, 1500, 60)
        for lap in 0..<3 {
            move(bottom, top, 1500, 1800, speed: 4)
            stand(top, 1800, 40)
            move(top, bottom, 1800, 1500, speed: 11, pauseAt: lap == 1 ? 0.5 : nil)
            stand(bottom, 1500, 90)
        }
        return pts
    }

    func testCountsRunsAndLifts() {
        let pts = handBuiltDay()
        let segs = Segmenter().segments(for: pts)
        XCTAssertEqual(segs.filter { $0.kind == .run }.count, 3)
        XCTAssertEqual(segs.filter { $0.kind == .lift }.count, 3)
    }

    func testPauseDoesNotSplitRun() {
        let segs = Segmenter().segments(for: handBuiltDay())
        let runs = segs.filter { $0.kind == .run }
        XCTAssertEqual(runs.count, 3, "a 40 s stop mid-run must stay one run")
        XCTAssertEqual(runs[1].stats.vertical, 300, accuracy: 25)
    }

    func testDayTotals() {
        let pts = handBuiltDay()
        let segs = Segmenter().segments(for: pts)
        let d = Segmenter.dayStats(pts: pts, segments: segs)
        XCTAssertEqual(d.vertical, 900, accuracy: 60)
        XCTAssertEqual(d.distance, 3600, accuracy: 250)
        XCTAssertEqual(d.topSpeed, 11, accuracy: 0.6)
        XCTAssertEqual(d.maxAlt, 1800, accuracy: 1)
        XCTAssertGreaterThan(d.liftTime, d.runTime, "the lift is slower than the run")
        XCTAssertEqual(d.runTime + d.liftTime + d.idleTime, d.totalTime, accuracy: 30)
        XCTAssertGreaterThan(d.calories, 0)
    }

    func testOrdinalsAndRanges() {
        let pts = handBuiltDay()
        let segs = Segmenter().segments(for: pts)
        XCTAssertEqual(segs.filter { $0.kind == .run }.map(\.ordinal), [1, 2, 3])
        XCTAssertEqual(segs.first?.start, 0)
        XCTAssertEqual(segs.last?.end, pts.count - 1)
        for (a, b) in zip(segs, segs.dropFirst()) { XCTAssertEqual(a.end + 1, b.start, "segments must tile the track") }
    }

    func testFlatWalkIsNotARun() {
        var pts: [TrackPoint] = []
        let a = Coord(lat: 46.5, lon: 7.9)
        for i in 0..<300 {
            let c = Geo.offset(a, metres: Double(i) * 3, bearing: 90)
            pts.append(TrackPoint(t: Double(i) * 2, lat: c.lat, lon: c.lon, alt: 1500 + sin(Double(i) / 9) * 1.5, speed: 1.5))
        }
        let segs = Segmenter().segments(for: pts)
        XCTAssertTrue(segs.allSatisfy { $0.kind == .idle })
    }

    func testDerivesSpeedWhenMissing() {
        var pts = handBuiltDay()
        for i in pts.indices { pts[i].speed = -1 }
        let segs = Segmenter().segments(for: pts)
        let d = Segmenter.dayStats(pts: pts, segments: segs)
        XCTAssertEqual(d.runs, 3)
        XCTAssertEqual(d.topSpeed, 11, accuracy: 1)
    }

    func testPitch() {
        let segs = Segmenter().segments(for: handBuiltDay())
        let run = segs.first { $0.kind == .run }!
        // 300 m over 1200 m of ground is about 14°.
        XCTAssertEqual(run.stats.avgPitch, 14, accuracy: 1.5)
        XCTAssertEqual(run.stats.maxPitch, 14, accuracy: 3)
    }
}

final class SimulatorTests: XCTestCase {
    func realMap() throws -> ResortMap {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "resort_map", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(ResortMap.self, from: Data(contentsOf: url))
    }

    func testSyntheticHillDayIsSegmentedSensibly() {
        let map = SkiDaySimulator.testHill()
        var sim = SkiDaySimulator(map: map, seed: 7)
        let pts = sim.generate(start: Date(timeIntervalSinceReferenceDate: 800_000_000))
        XCTAssertGreaterThan(pts.count, 3000)
        let rec = Segmenter().recording(from: pts, map: map)
        XCTAssertGreaterThan(rec.stats.runs, 5)
        XCTAssertEqual(Double(rec.stats.lifts), Double(rec.stats.runs), accuracy: 3)
        XCTAssertGreaterThan(rec.stats.vertical, 2000)
        XCTAssertLessThan(rec.stats.topSpeed, 30, "nobody on this hill does 108 km/h")
        XCTAssertTrue(rec.runs.contains { $0.name != nil }, "runs should be matched to trail names")
        XCTAssertTrue(rec.liftRides.contains { $0.name != nil })
    }

    func testDeterministic() {
        let map = SkiDaySimulator.testHill()
        var a = SkiDaySimulator(map: map, seed: 42), b = SkiDaySimulator(map: map, seed: 42)
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        XCTAssertEqual(a.generate(start: start), b.generate(start: start))
    }

    func testRealResortDay() throws {
        let map = try realMap()
        XCTAssertGreaterThan(map.trails.count, 50)
        XCTAssertGreaterThan(map.lifts.count, 4)
        var sim = SkiDaySimulator(map: map, seed: 3)
        let pts = sim.generate(start: Date(timeIntervalSinceReferenceDate: 800_000_000))
        var oriented = map
        oriented.orient()
        let rec = Segmenter().recording(from: pts, map: oriented)
        print("real resort day: runs \(rec.stats.runs) lifts \(rec.stats.lifts) vert \(Int(rec.stats.vertical)) top \(rec.stats.topSpeed * 3.6) km/h dist \(Int(rec.stats.distance))")
        print(rec.segments.filter { $0.kind != .idle }.prefix(14).map { "\($0.kind.rawValue):\($0.name ?? "?") \(Int($0.stats.vertical))m" })
        XCTAssertGreaterThan(rec.stats.runs, 6)
        XCTAssertGreaterThan(rec.stats.lifts, 6)
        XCTAssertGreaterThan(rec.stats.vertical, 1500)
        XCTAssertLessThan(rec.stats.topSpeed * 3.6, 110)
        // Vertical skied cannot exceed vertical ridden by much.
        let lifted = rec.liftRides.reduce(0) { $0 + $1.stats.vertical }
        XCTAssertLessThan(rec.stats.vertical, lifted * 1.25 + 200)
    }

    func testOverpassParser() throws {
        let json = """
            {"elements":[
            {"type":"way","id":1,"tags":{"aerialway":"chair_lift","name":"Blue Chair","aerialway:occupancy":"4"},"geometry":[{"lat":46.5,"lon":7.9},{"lat":46.51,"lon":7.9}]},
            {"type":"way","id":2,"tags":{"piste:type":"downhill","piste:difficulty":"advanced","name":"Face"},"geometry":[{"lat":46.51,"lon":7.9},{"lat":46.5,"lon":7.9}]},
            {"type":"way","id":3,"tags":{"aerialway":"station"},"geometry":[{"lat":46.5,"lon":7.9},{"lat":46.5,"lon":7.901}]},
            {"type":"way","id":4,"tags":{"piste:type":"downhill","area":"yes"},"geometry":[{"lat":46.5,"lon":7.9},{"lat":46.5,"lon":7.901}]}
            ]}
            """
        let map = try OverpassParser.parse(Data(json.utf8))
        XCTAssertEqual(map.lifts.map(\.name), ["Blue Chair"])
        XCTAssertEqual(map.lifts.first?.kindLabel, "4-seat chair")
        XCTAssertEqual(map.trails.map(\.name), ["Face"])
        XCTAssertEqual(map.trails.first?.difficulty, .advanced)
    }

    func testOverpassTimeoutIsAnErrorNotAnEmptyResort() {
        // What the public server actually sends when a query runs out of time: HTTP 200, no elements.
        let json = #"{"version":0.6,"elements":[],"remark":"runtime error: Query timed out in \"query\" at line 1 after 2 seconds."}"#
        XCTAssertThrowsError(try OverpassParser.parse(Data(json.utf8))) { XCTAssertTrue($0 is OverpassParser.Failure) }
        XCTAssertNoThrow(try OverpassParser.parse(Data(#"{"elements":[]}"#.utf8)))
    }

    func testOrientFlipsUphillTrails() {
        var map = ResortMap()
        map.trails = [Trail(id: "a", name: "A", difficulty: .easy, coords: [Coord(lat: 1, lon: 1), Coord(lat: 2, lon: 2)], elevs: [1000, 1400])]
        map.lifts = [Lift(id: "l", name: "L", kind: "gondola", coords: [Coord(lat: 2, lon: 2), Coord(lat: 1, lon: 1)], elevs: [1400, 1000])]
        map.orient()
        XCTAssertEqual(map.trails[0].elevs, [1400, 1000])
        XCTAssertEqual(map.trails[0].coords.first, Coord(lat: 2, lon: 2))
        XCTAssertEqual(map.lifts[0].elevs, [1000, 1400])
    }
}

final class FileTests: XCTestCase {
    func testGPXRoundTrip() throws {
        let pts = (0..<50).map { TrackPoint(t: 800_000_000 + Double($0) * 2, lat: 49.4 + Double($0) * 1e-4, lon: -123.2, alt: 1200 - Double($0), speed: 9.5, hr: 140) }
        let xml = GPX.export(points: pts, name: "Test & <day>")
        let file = try GPX.parse(Data(xml.utf8))
        XCTAssertEqual(file.tracks.count, 1)
        let back = file.tracks[0]
        XCTAssertEqual(back.count, 50)
        XCTAssertEqual(back[10].lat, pts[10].lat, accuracy: 1e-6)
        XCTAssertEqual(back[10].alt, pts[10].alt, accuracy: 0.1)
        XCTAssertEqual(back[10].t, pts[10].t, accuracy: 0.01)
        XCTAssertEqual(back[10].speed, 9.5, accuracy: 0.01)
        XCTAssertEqual(back[10].hr, 140)
        XCTAssertEqual(file.name, "Test & <day>")
    }

    func testGPXRouteAndWaypoints() throws {
        let xml = """
            <?xml version="1.0"?><gpx version="1.1" creator="x"><wpt lat="46.5" lon="7.9"><ele>2100</ele><name>Hut</name></wpt>
            <rte><name>Tour</name><rtept lat="46.5" lon="7.9"><ele>1500</ele></rtept><rtept lat="46.52" lon="7.91"><ele>1900</ele></rtept></rte></gpx>
            """
        let f = try GPX.parse(Data(xml.utf8))
        XCTAssertEqual(f.waypoints.first?.name, "Hut")
        XCTAssertEqual(f.waypoints.first?.alt, 2100)
        XCTAssertEqual(f.routes.first?.name, "Tour")
        XCTAssertEqual(f.routes.first?.elevs, [1500, 1900])
        XCTAssertTrue(f.tracks.isEmpty)
    }

    func testGPXRejectsGarbage() {
        XCTAssertThrowsError(try GPX.parse(Data("not xml at all".utf8)))
        XCTAssertThrowsError(try GPX.parse(Data("<gpx></gpx>".utf8)))
    }

    func testKML() throws {
        let xml = """
            <?xml version="1.0"?><kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2"><Document><name>Trip</name>
            <Placemark><name>Summit</name><Point><coordinates>7.9,46.5,2500</coordinates></Point></Placemark>
            <Placemark><name>Skin track</name><LineString><coordinates>7.9,46.5,1500 7.91,46.51,1700
            7.92,46.52,1900</coordinates></LineString></Placemark>
            <Placemark><gx:Track><when>2026-01-10T10:00:00Z</when><gx:coord>7.9 46.5 1500</gx:coord><when>2026-01-10T10:00:10Z</when><gx:coord>7.901 46.5 1490</gx:coord></gx:Track></Placemark>
            </Document></kml>
            """
        let f = try KML.parse(Data(xml.utf8))
        XCTAssertEqual(f.waypoints.first?.name, "Summit")
        XCTAssertEqual(f.waypoints.first?.coord.lat, 46.5)
        XCTAssertEqual(f.routes.first?.coords.count, 3)
        XCTAssertEqual(f.routes.first?.elevs, [1500, 1700, 1900])
        XCTAssertEqual(f.tracks.first?.count, 2)
        XCTAssertEqual(f.tracks.first?.last?.alt, 1490)
    }

    func testTrackCodecRoundTrip() {
        let pts = [TrackPoint(t: 1, lat: 2, lon: 3, alt: 4, speed: 5, hr: 6), TrackPoint(t: 7, lat: 8, lon: 9, alt: 10)]
        XCTAssertEqual(TrackCodec.decode(TrackCodec.encode(pts)), pts)
        XCTAssertEqual(TrackCodec.decode(Data()), [])
    }
}

final class AggregateTests: XCTestCase {
    func rec(_ day: Int, vertical: Double, runs: Int, top: Double, resort: String = "A") -> Recording {
        var s = DayStats()
        s.vertical = vertical; s.runs = runs; s.topSpeed = top; s.distance = vertical * 5; s.tallestRun = vertical / Double(max(1, runs))
        let start = Date(timeIntervalSinceReferenceDate: 790_000_000 + Double(day) * 86400)
        return Recording(id: UUID(), start: start, end: start.addingTimeInterval(3600), sport: .ski, resortName: resort, stats: s, segments: [], pointCount: 0)
    }

    func testTotals() {
        let t = Totals([rec(0, vertical: 3000, runs: 10, top: 20), rec(0, vertical: 1000, runs: 4, top: 25), rec(3, vertical: 5000, runs: 15, top: 18, resort: "B")])
        XCTAssertEqual(t.days, 2, "two recordings on one date are one day")
        XCTAssertEqual(t.runs, 29)
        XCTAssertEqual(t.vertical, 9000)
        XCTAssertEqual(t.topSpeed, 25)
        XCTAssertEqual(t.bestDayVertical, 5000)
        XCTAssertEqual(t.resorts, ["A", "B"])
        XCTAssertEqual(t.avgVerticalPerDay, 4500)
    }

    func testLeaderboardRanksAndTies() {
        var a = Totals(), b = Totals(), c = Totals()
        a.vertical = 100; b.vertical = 300; c.vertical = 300
        let ranked = Leaderboard.rank([("a", "A", true, a), ("b", "B", false, b), ("c", "C", false, c)], by: .vertical)
        XCTAssertEqual(ranked.map(\.rank), [1, 1, 3])
        XCTAssertEqual(ranked.last?.isMe, true)
        XCTAssertEqual(LeaderboardStat.allCases.count, 8)
    }

    func testCumulativeVertical() {
        let recs = [rec(5, vertical: 2000, runs: 5, top: 1), rec(1, vertical: 1000, runs: 5, top: 1)]
        let season = Season(containing: recs[0].start)
        let c = SeasonMath.cumulativeVertical(recs, season: season)
        XCTAssertEqual(c.map(\.vertical), [1000, 3000])
        XCTAssertLessThan(c[0].day, c[1].day)
        XCTAssertEqual(SeasonMath.change(150, 100), 0.5)
        XCTAssertNil(SeasonMath.change(150, 0))
    }

    func testRouteProfile() {
        let a = Coord(lat: 46.5, lon: 7.9)
        let coords = [a, Geo.offset(a, metres: 1000, bearing: 0), Geo.offset(a, metres: 2000, bearing: 0)]
        let p = RouteProfile(coords: coords, elevs: [1000, 1577, 1400])
        XCTAssertEqual(p.distance, 2000, accuracy: 2)
        XCTAssertEqual(p.ascent, 577, accuracy: 0.1)
        XCTAssertEqual(p.descent, 177, accuracy: 0.1)
        XCTAssertEqual(p.legs[0].grade, 30, accuracy: 0.2)
        XCTAssertEqual(RouteProfile.band(31), 3)
        XCTAssertEqual(RouteProfile.band(-12), 0)
    }

    func testTerrainGridSlopeAndAspect() {
        // A plane that drops 100 m per 100 m toward the east: 45° slope, facing east (90°).
        let o = Coord(lat: 46.5, lon: 7.9)
        let ne = Geo.offset(Geo.offset(o, metres: 400, bearing: 0), metres: 400, bearing: 90)
        let b = Geo.Bounds(minLat: o.lat, minLon: o.lon, maxLat: ne.lat, maxLon: ne.lon)
        var elevs: [Double] = []
        for _ in 0..<5 { for c in 0..<5 { elevs.append(2000 - Double(c) * 100) } }
        let cells = TerrainGrid(bounds: b, rows: 5, cols: 5, elevs: elevs).cells()
        let mid = cells.first { $0.row == 2 && $0.col == 2 }!
        XCTAssertEqual(mid.slope, 45, accuracy: 1)
        XCTAssertEqual(mid.aspect, 90, accuracy: 1)
        XCTAssertGreaterThan(TerrainGrid.firstLight(mid), 0.95)
        XCTAssertEqual(TerrainGrid.sampleCoords(bounds: b, rows: 5, cols: 5).count, 25)
    }
}

/// Detection on tracks degraded to what a phone in a pocket really produces, rather than the simulator's
/// clean output: errors of several metres that wander slowly, a drifting altitude, and sometimes no speed.
final class NoisyTrackTests: XCTestCase {
    /// Adds slowly-wandering (autocorrelated) error, which is how GPS error behaves, unlike white noise.
    func degrade(_ clean: [TrackPoint], horizontal: Double, vertical: Double, drift: Double, keepSpeed: Bool, seed: UInt64) -> [TrackPoint] {
        var rng = SeededRandom(seed: seed)
        var ex = 0.0, ey = 0.0, ez = 0.0
        var out: [TrackPoint] = []
        for (i, p) in clean.enumerated() {
            let dt = i > 0 ? p.t - clean[i - 1].t : 2
            // Errors decorrelate over roughly 20 s horizontally and 30 s vertically.
            let ah = exp(-dt / 20), av = exp(-dt / 30)
            ex = ex * ah + rng.gauss() * horizontal * (1 - ah * ah).squareRoot()
            ey = ey * ah + rng.gauss() * horizontal * (1 - ah * ah).squareRoot()
            ez = ez * av + rng.gauss() * vertical * (1 - av * av).squareRoot()
            let moved = Geo.offset(Geo.offset(p.coord, metres: abs(ex), bearing: ex >= 0 ? 90 : 270), metres: abs(ey), bearing: ey >= 0 ? 0 : 180)
            let slow = drift * sin((p.t - clean[0].t) / 1800 * 2 * .pi)
            out.append(TrackPoint(t: p.t, lat: moved.lat, lon: moved.lon, alt: p.alt + ez + slow, speed: keepSpeed ? max(0, p.speed + rng.gauss() * 0.4) : -1))
        }
        return out
    }

    func cleanDay() throws -> (ResortMap, [TrackPoint], Recording) {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "resort_map", withExtension: "json", subdirectory: "Fixtures"))
        var map = try JSONDecoder().decode(ResortMap.self, from: Data(contentsOf: url))
        map.orient()
        var sim = SkiDaySimulator(map: map, seed: 11, options: .init(interval: 2, length: 4 * 3600, skill: 0.6, lunch: true, heartRate: false, gpsNoise: 0, altNoise: 0))
        let pts = sim.generate(start: Date(timeIntervalSinceReferenceDate: 800_000_000))
        return (map, pts, Segmenter().recording(from: pts, map: map))
    }

    func check(_ label: String, horizontal: Double, vertical: Double, drift: Double, keepSpeed: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        let (map, clean, truth) = try cleanDay()
        let noisy = degrade(clean, horizontal: horizontal, vertical: vertical, drift: drift, keepSpeed: keepSpeed, seed: 5)
        let rec = Segmenter().recording(from: noisy, map: map)
        let named = Double(rec.runs.filter { $0.name != nil }.count) / Double(max(1, rec.runs.count))
        print(String(
            format: "noise[%@] runs %d vs %d · lifts %d vs %d · vertical %.0f vs %.0f · top %.1f vs %.1f km/h · named %.0f%%", label, rec.stats.runs, truth.stats.runs,
            rec.stats.lifts, truth.stats.lifts, rec.stats.vertical, truth.stats.vertical, rec.stats.topSpeed * 3.6, truth.stats.topSpeed * 3.6, named * 100))
        XCTAssertEqual(Double(rec.stats.runs), Double(truth.stats.runs), accuracy: max(2, Double(truth.stats.runs) * 0.12), "run count", file: file, line: line)
        XCTAssertEqual(Double(rec.stats.lifts), Double(truth.stats.lifts), accuracy: max(2, Double(truth.stats.lifts) * 0.12), "lift count", file: file, line: line)
        XCTAssertEqual(rec.stats.vertical, truth.stats.vertical, accuracy: truth.stats.vertical * 0.10, "vertical", file: file, line: line)
        XCTAssertEqual(rec.stats.topSpeed, truth.stats.topSpeed, accuracy: truth.stats.topSpeed * 0.20, "top speed", file: file, line: line)
    }

    func testPhoneGPSWithReportedSpeed() throws { try check("phone, 5 m / 6 m, speed", horizontal: 5, vertical: 6, drift: 10, keepSpeed: true) }
    func testImportedTrackWithoutSpeed() throws { try check("import, 5 m / 6 m, no speed", horizontal: 5, vertical: 6, drift: 10, keepSpeed: false) }
    func testPoorReception() throws { try check("poor, 10 m / 12 m, speed", horizontal: 10, vertical: 12, drift: 15, keepSpeed: true) }
}
