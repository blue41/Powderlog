import XCTest

@testable import PowderCore

final class ImportTests: XCTestCase {
    /// Builds a real archive with the system `zip` tool, so the reader is tested against someone else's writer.
    func makeZip(_ files: [String: Data], stored: Bool = false, folder: String? = nil) throws -> Data {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("powder-zip-\(UUID().uuidString)")
        let content = folder.map { dir.appendingPathComponent($0) } ?? dir
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, data) in files { try data.write(to: content.appendingPathComponent(name)) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = dir
        p.arguments = ["-q", "-r"] + (stored ? ["-0"] : []) + ["out.zip", "."] + ["-x", "out.zip"]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return try Data(contentsOf: dir.appendingPathComponent("out.zip"))
    }

    func simulatedDay() -> ([TrackPoint], Recording) {
        var sim = SkiDaySimulator(map: SkiDaySimulator.testHill(), seed: 21, options: .init(interval: 2, length: 2 * 3600, skill: 0.6, lunch: false, heartRate: false))
        let pts = sim.generate(start: Date(timeIntervalSince1970: 1_706_196_100))
        return (pts, Segmenter().recording(from: pts))
    }

    /// A Slopes-shaped backup made from a simulated day, with the day's own runs and lifts as its actions.
    func slopesArchive(_ pts: [TrackPoint], _ rec: Recording, gpsName: String = "GPS.csv", folder: String? = nil) throws -> Data {
        let csv = pts.map { String(format: "%.6f,%.6f,%.6f,%.1f,%.1f,%.6f,%.1f,%.1f", $0.t + SlopesFile.epochOffset, $0.lat, $0.lon, $0.alt, 0.0, max(0, $0.speed), 4.0, 6.0) }.joined(separator: "\n")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: -7 * 3600)
        f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let actions = rec.segments.filter { $0.kind != .idle }.map { s in
            "<Action start=\"\(f.string(from: Date(timeIntervalSinceReferenceDate: s.startTime)))\" end=\"\(f.string(from: Date(timeIntervalSinceReferenceDate: s.endTime)))\" type=\"\(s.kind == .run ? "Run" : "Lift")\" numberOfType=\"\(s.ordinal)\" topSpeed=\"12.5\"/>"
        }.joined(separator: "\n")
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Activity locationName=\"Test &amp; Hill\" sport=\"snowboard\" somethingNew=\"1\">\n<Actions>\n\(actions)\n</Actions>\n</Activity>"
        return try makeZip([gpsName: Data(csv.utf8), "Metadata.xml": Data(xml.utf8)], folder: folder)
    }

    func testZipReadsDeflatedAndStoredEntries() throws {
        let text = Data(String(repeating: "powder day, ", count: 4000).utf8)
        let small = Data("hi".utf8)
        for stored in [false, true] {
            let zip = try makeZip(["big.txt": text, "small.txt": small, "empty.txt": Data()], stored: stored)
            let entries = try Zip.entries(zip).filter { !$0.isDirectory }
            XCTAssertEqual(Set(entries.map(\.baseName)), ["big.txt", "small.txt", "empty.txt"])
            let big = try XCTUnwrap(entries.first { $0.baseName == "big.txt" })
            XCTAssertEqual(big.method, stored ? 0 : 8)
            XCTAssertEqual(try Zip.extract(big, from: zip), text)
            XCTAssertEqual(try Zip.extract(XCTUnwrap(entries.first { $0.baseName == "small.txt" }), from: zip), small)
            XCTAssertEqual(try Zip.extract(XCTUnwrap(entries.first { $0.baseName == "empty.txt" }), from: zip), Data())
        }
    }

    func testZipWorksOnASliceAndRejectsGarbage() throws {
        let zip = try makeZip(["a.txt": Data("hello".utf8)])
        let padded = Data([1, 2, 3]) + zip
        let slice = padded.dropFirst(3)
        XCTAssertEqual(try Zip.extract(XCTUnwrap(Zip.entries(slice).first { $0.baseName == "a.txt" }), from: slice), Data("hello".utf8))
        XCTAssertThrowsError(try Zip.entries(Data("<gpx></gpx>".utf8)))
        XCTAssertThrowsError(try Zip.entries(Data([0x50, 0x4B] + [UInt8](repeating: 7, count: 60))))
        var truncated = zip
        truncated.removeLast(30)
        XCTAssertThrowsError(try Zip.entries(truncated))
    }

    /// The three rows a Slopes user published from their own RawGPS.csv.
    func testRealGPSRows() throws {
        let rows = """
        1706196100.182000,39.60877,-105.942,2845.7,42.1,3.234756,3.8,7.4
        1706196101.181000,39.60877,-105.942,2845.7,40.4,2.488026,4.2,6.4
        1706196120.988000,39.60878,-105.942,2848.8,165.7,0,4.7,4.8
        """
        let pts = SlopesFile.parseCSV(rows)
        XCTAssertEqual(pts.count, 3)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: pts[0].date)
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute, c.second], [2024, 1, 25, 15, 21, 40])
        XCTAssertEqual(pts[0].lat, 39.60877)
        XCTAssertEqual(pts[0].lon, -105.942)
        XCTAssertEqual(pts[0].alt, 2845.7)
        XCTAssertEqual(pts[0].speed, 3.234756)
        XCTAssertEqual(pts[2].speed, 0)
        XCTAssertEqual(pts[2].t - pts[0].t, 20.806, accuracy: 0.001)
    }

    func testGPSRowsTolerateHeadersBlanksAndBadFixes() {
        let text = "time,lat,lon,alt\r\n1706196100.0,39.6,-105.9,2800,0,1,5,5\r\n\r\nnot,a,row\r\n1706196102.0,39.6001,-105.9,2801,0,-1,500,5\r\n1706196101.0,39.60005,-105.9,2800.5,0,-1,5,5\r\n1706196101.0,39.7,-105.9,2800.5\r\n0,0,0,0\n"
        let pts = SlopesFile.parseCSV(text)
        XCTAssertEqual(pts.map { $0.t + SlopesFile.epochOffset }, [1_706_196_100, 1_706_196_101], "sorted, the 500 m fix and the repeated time dropped")
        XCTAssertEqual(pts[1].speed, -1, "a negative speed means unknown")
    }

    /// The two Action lines the same write-up shows, inside a root element whose name and attributes are unknown.
    func testRealActionLines() {
        let xml = """
        <?xml version="1.0"?>
        <Whatever unknown="x">
          <Action start="2024-01-25 09:13:30 -0700" end="2024-01-25 09:24:29 -0700" type="Lift" numberOfType="1" extra="y"/>
          <Action start="2024-01-25 09:27:35 -0700" end="2024-01-25 09:32:36 -0700" type="Run" numberOfType="1"></Action>
          <Action start="2024-01-25 09:40:00 -0700" end="2024-01-25 09:39:00 -0700" type="Run"/>
          <Action start="nonsense" end="2024-01-25 09:39:00 -0700" type="Run"/>
          <Action start="2024-01-25 10:00:00 -0700" end="2024-01-25 10:05:00 -0700" type="Something"/>
        </Whatever>
        """
        let m = SlopesFile.parseMetadata(Data(xml.utf8))
        XCTAssertEqual(m.actions.count, 2)
        XCTAssertEqual(m.actions[0].kind, .lift)
        XCTAssertEqual(m.actions[1].kind, .run)
        XCTAssertEqual(m.actions[1].number, 1)
        XCTAssertEqual(m.actions[0].end - m.actions[0].start, 659)
        XCTAssertEqual(Date(timeIntervalSinceReferenceDate: m.actions[0].start).timeIntervalSince1970, 1_706_199_210, "09:13:30 at UTC−7")
        XCTAssertNil(m.locationName)
        XCTAssertNil(m.sport)
    }

    func testSlopesFileRoundTrip() throws {
        let (pts, rec) = simulatedDay()
        for (gpsName, folder) in [("GPS.csv", nil), ("RawGPS.csv", nil), ("GPS.csv", "Day 12")] as [(String, String?)] {
            let archive = try slopesArchive(pts, rec, gpsName: gpsName, folder: folder)
            XCTAssertTrue(SlopesFile.matches(try Zip.entries(archive)))
            let file = try SlopesFile.parse(archive)
            XCTAssertEqual(file.gpsFile, gpsName)
            XCTAssertEqual(file.points.count, pts.count)
            XCTAssertEqual(file.points[0].t, pts[0].t, accuracy: 0.001)
            XCTAssertEqual(file.points.last?.lat ?? 0, pts.last?.lat ?? 1, accuracy: 0.000001)
            XCTAssertEqual(file.locationName, "Test & Hill")
            XCTAssertEqual(file.sport, .snowboard)
            XCTAssertEqual(file.runCount, rec.stats.runs)
            XCTAssertEqual(file.actions.filter { $0.kind == .lift }.count, rec.stats.lifts)
        }
    }

    func testSlopesBoundariesAreKept() throws {
        let (pts, rec) = simulatedDay()
        let file = try SlopesFile.parse(try slopesArchive(pts, rec))
        let segs = Segmenter().segments(for: file.points, boundaries: file.actions.map { ($0.kind, $0.start, $0.end) }, map: SkiDaySimulator.testHill())
        let stats = Segmenter.dayStats(pts: file.points, segments: segs)
        XCTAssertEqual(stats.runs, rec.stats.runs)
        XCTAssertEqual(stats.lifts, rec.stats.lifts)
        XCTAssertEqual(stats.vertical, rec.stats.vertical, accuracy: rec.stats.vertical * 0.03)
        // Segments cover the whole track once, in order, with no overlaps.
        XCTAssertEqual(segs.first?.start, 0)
        XCTAssertEqual(segs.last?.end, file.points.count - 1)
        for (a, b) in zip(segs, segs.dropFirst()) { XCTAssertEqual(b.start, a.end + 1) }
        XCTAssertTrue(segs.contains { $0.kind == .run && $0.name != nil }, "names still come from the map")

        // Merge two runs into one action: the imported day must follow the file, not this app's own detection.
        var actions = file.actions
        let runs = actions.indices.filter { actions[$0].kind == .run }
        actions[runs[0]].end = actions[runs[1]].end
        actions.removeSubrange((runs[0] + 1)...runs[1])
        let fewer = Segmenter().segments(for: file.points, boundaries: actions.map { ($0.kind, $0.start, $0.end) })
        XCTAssertEqual(fewer.filter { $0.kind == .run }.count, rec.stats.runs - 1)

        // Re-matching to a map renames but never moves a boundary.
        let renamed = Segmenter.named(fewer, pts: file.points, map: SkiDaySimulator.testHill())
        XCTAssertEqual(renamed.map(\.start), fewer.map(\.start))
        XCTAssertEqual(renamed.map(\.end), fewer.map(\.end))
    }

    func testNotASlopesFile() throws {
        let zip = try makeZip(["notes.txt": Data("hello".utf8)])
        XCTAssertFalse(SlopesFile.matches(try Zip.entries(zip)))
        XCTAssertThrowsError(try SlopesFile.parse(zip))
        XCTAssertThrowsError(try SlopesFile.parse(try makeZip(["GPS.csv": Data("no numbers here".utf8)])))
    }

    /// An export that writes each lift ride and run as its own track or segment is still one day.
    func testGPXWithATrackPerRunIsOneDay() throws {
        let (pts, rec) = simulatedDay()
        let f = ISO8601DateFormatter()
        func trk(_ range: ClosedRange<Int>, _ name: String) -> String {
            "<trk><name>\(name)</name><trkseg>" + pts[range].map { "<trkpt lat=\"\($0.lat)\" lon=\"\($0.lon)\"><ele>\($0.alt)</ele><time>\(f.string(from: $0.date))</time></trkpt>" }.joined() + "</trkseg></trk>"
        }
        let moving = rec.segments.filter { $0.kind != .idle }
        let gpx = "<?xml version=\"1.0\"?><gpx version=\"1.1\" creator=\"test\">" + moving.map { trk($0.start...$0.end, "\($0.kind) \($0.ordinal)") }.joined() + "</gpx>"
        let file = try GPX.parse(Data(gpx.utf8))
        XCTAssertEqual(file.tracks.count, moving.count)
        let days = file.days()
        XCTAssertEqual(days.count, 1)
        let merged = Segmenter().recording(from: days[0])
        XCTAssertEqual(Double(merged.stats.runs), Double(rec.stats.runs), accuracy: 1)
        XCTAssertEqual(merged.stats.vertical, rec.stats.vertical, accuracy: rec.stats.vertical * 0.08)
    }

    func testTracksFarApartStaySeparateDays() {
        func track(_ start: TimeInterval) -> [TrackPoint] { (0..<20).map { TrackPoint(t: start + Double($0) * 5, lat: 46, lon: 7, alt: 1500) } }
        var file = ImportedFile()
        file.tracks = [track(100_000 + 20 * 3600), track(100_000), track(100_000 + 1800), track(100_000 + 50)]
        let days = file.days()
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(days[0].count, 50, "overlapping pieces merge without repeating a time")
        XCTAssertEqual(days[0].map(\.t), days[0].map(\.t).sorted())
        XCTAssertEqual(days[1].count, 20)
    }

    func testDaysStoredBeforeSegmentSourceStillDecode() throws {
        var (_, rec) = simulatedDay()
        rec.segmentSource = "slopes"
        XCTAssertEqual(try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(rec)).segmentSource, "slopes")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(rec)) as? [String: Any])
        json.removeValue(forKey: "segmentSource")
        XCTAssertNil(try JSONDecoder().decode(Recording.self, from: JSONSerialization.data(withJSONObject: json)).segmentSource)
    }
}
