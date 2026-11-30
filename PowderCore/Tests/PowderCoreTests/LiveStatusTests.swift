import XCTest

@testable import PowderCore

/// The live recording screen: what the status line says, and that names shown there reach the saved day.
final class LiveStatusTests: XCTestCase {
    func point(_ t: Double, alt: Double, speed: Double) -> TrackPoint { TrackPoint(t: t, lat: 46.5 + t * 0.00001, lon: 7.9, alt: alt, speed: speed) }

    func testStatusFollowsTheLatestFixNotTheSettledSegment() {
        // Came to a stop at the bottom of a run the segments still call a run.
        let stopped = (0..<20).map { point(Double($0), alt: 1500 - Double(min($0, 14)) * 3, speed: $0 < 15 ? 9 : 0) }
        XCTAssertEqual(Segmenter.liveKind(stopped, settled: .run), .idle, "0 km/h is never 'on a run'")
        XCTAssertEqual(Segmenter.liveKind(stopped, settled: .lift), .idle)
        // Set off downhill while the segments still say idle.
        let dropping = (0..<20).map { point(Double($0), alt: 1500 - Double($0) * 2.5, speed: 2.5) }
        XCTAssertEqual(Segmenter.liveKind(dropping, settled: .idle), .run, "9 km/h downhill is never 'standing by'")
        // Carried uphill while the segments still say idle.
        let climbing = (0..<20).map { point(Double($0), alt: 1500 + Double($0) * 2, speed: 4) }
        XCTAssertEqual(Segmenter.liveKind(climbing, settled: .idle), .lift)
        // Moving on the flat is not yet either; the screen calls it "On the move".
        let flat = (0..<20).map { point(Double($0), alt: 1500, speed: 2.5) }
        XCTAssertEqual(Segmenter.liveKind(flat, settled: .idle), .idle)
        // While moving, the settled segment decides between run and lift, so altitude noise cannot flip it.
        XCTAssertEqual(Segmenter.liveKind(climbing, settled: .run), .run)
        XCTAssertEqual(Segmenter.liveKind(dropping, settled: .lift), .lift)
        // Too little to go on.
        XCTAssertEqual(Segmenter.liveKind([], settled: .run), .idle)
        XCTAssertEqual(Segmenter.liveKind(Array(dropping.prefix(3)), settled: .idle), .idle)
        // A source that reports no speed: it is worked out from the positions.
        let noSpeed = (0..<20).map { TrackPoint(t: Double($0), lat: 46.5 + Double($0) * 0.00005, lon: 7.9, alt: 1500 - Double($0) * 2.5) }
        XCTAssertEqual(Segmenter.liveKind(noSpeed, settled: .idle), .run)
        XCTAssertEqual(Segmenter.liveSpeed(noSpeed), 5.56, accuracy: 0.05, "the number shown is the one the status is judged by")
        XCTAssertEqual(Segmenter.liveSpeed(stopped), 0)
        XCTAssertEqual(Segmenter.liveSpeed([]), 0)
    }

    func segment(_ id: Int, _ kind: SegmentKind, _ start: Double, _ end: Double, name: String? = nil, difficulty: Difficulty? = nil) -> Segment {
        Segment(id: id, kind: kind, start: Int(start), end: Int(end), startTime: start, endTime: end, stats: SegmentStats(), name: name, difficulty: difficulty)
    }

    func testNamesShownLiveAreKeptWhenALaterPassFindsNone() {
        let live = [segment(0, .lift, 0, 300, name: "Quad"), segment(1, .idle, 301, 330), segment(2, .run, 331, 500, name: "Slash", difficulty: .advanced)]
        // The same day a few fixes later: the run is longer and no longer matched; the lift is matched to another name.
        let fresh = [segment(0, .lift, 0, 300, name: "Express"), segment(1, .idle, 301, 330), segment(2, .run, 331, 512), segment(3, .idle, 513, 520)]
        let kept = Segmenter.keepingNames(from: live, in: fresh)
        XCTAssertEqual(kept.map(\.name), ["Express", nil, "Slash", nil], "a missing name is filled in; a found one wins; idle is never named")
        XCTAssertEqual(kept[2].difficulty, .advanced)
        XCTAssertEqual(kept.map(\.end), fresh.map(\.end), "nothing but names changes")
        // A lift's name is not given to a run, nor a morning run's to an afternoon one.
        XCTAssertNil(Segmenter.keepingNames(from: [segment(0, .lift, 331, 500, name: "Quad")], in: [segment(0, .run, 331, 512)])[0].name)
        XCTAssertNil(Segmenter.keepingNames(from: [segment(0, .run, 0, 100, name: "Slash")], in: [segment(0, .run, 900, 1000)])[0].name)
        XCTAssertEqual(Segmenter.keepingNames(from: [], in: fresh), fresh)
    }

    /// Records a simulated day on the real demo trail map the way the recorder does (segments redone every six
    /// fixes), and saves it at every point where the live screen was naming the run in progress.
    func testARunNamedOnTheLiveScreenIsNamedInTheSavedDay() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "resort_map", withExtension: "json", subdirectory: "Fixtures"))
        var map = try JSONDecoder().decode(ResortMap.self, from: Data(contentsOf: url))
        map.orient()
        var sim = SkiDaySimulator(map: map, seed: 5, options: .init(interval: 2, length: 3 * 3600, skill: 0.65, lunch: false))
        let pts = sim.generate(start: Date(timeIntervalSince1970: 1_706_196_100))
        var live: [Segment] = []
        var checked = 0, lostBefore = 0
        for n in 30..<min(pts.count, 2500) {
            if n % 6 == 0 { live = Segmenter.keepingNames(from: live, in: Segmenter().segments(for: Array(pts[..<n]), map: map)) }
            // Every third fix is plenty, and keeps the test quick.
            guard n % 3 == 2, let current = live.last, current.kind == .run, current.name != nil else { continue }
            checked += 1
            let saved = Segmenter().recording(from: Array(pts[..<n]), map: map).segments
            func sameRun(_ list: [Segment]) -> Segment? { list.last { $0.kind == .run && $0.startTime < current.endTime && $0.endTime > current.startTime } }
            if sameRun(saved)?.name == nil { lostBefore += 1 }
            XCTAssertNotNil(sameRun(Segmenter.keepingNames(from: live, in: saved))?.name, "saved after \(n) fixes, the run shown as \(current.name ?? "") lost its name")
        }
        XCTAssertGreaterThan(checked, 100)
        XCTAssertGreaterThan(lostBefore, 0, "without the carry-over this day does lose a name, so the check above means something")
    }
}
