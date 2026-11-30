import XCTest
@testable import Powderlog

/// A location source the test drives by hand.
private final class ScriptedSource: LocationSource {
    var onPoint: ((TrackPoint) -> Void)?
    var onProblem: ((String?) -> Void)?
    var isSimulated: Bool { true }
    /// What `start()` reports, as the device source does when location access is refused.
    var problemOnStart: String?
    func start() { if let problemOnStart { onProblem?(problemOnStart) } }
    func stop() {}
}

final class RecorderTests: XCTestCase {
    func point(_ t: Double, alt: Double, speed: Double) -> TrackPoint { TrackPoint(t: t, lat: 46.5 + t * 0.00002, lon: 7.9, alt: alt, speed: speed) }

    /// Start with location refused: the recorder is blocked, not recording with Pause and Finish to press.
    func testRefusedLocationBlocksInsteadOfLookingLikeARecording() {
        let engine = RecordingEngine()
        XCTAssertFalse(engine.isBlocked)
        let source = ScriptedSource()
        source.problemOnStart = "Location access is off. Turn it on in Settings to record."
        engine.start(source: source, sport: .ski, map: nil)
        XCTAssertTrue(engine.isBlocked)
        XCTAssertEqual(engine.problem, source.problemOnStart)

        // Access granted in Settings: the source clears the problem and fixes start to arrive.
        source.onProblem?(nil)
        XCTAssertFalse(engine.isBlocked)
        source.onPoint?(point(0, alt: 1500, speed: 0))
        // Losing access once fixes exist is a warning on the live screen, not a dead end.
        source.onProblem?(source.problemOnStart)
        XCTAssertFalse(engine.isBlocked)

        // "Not now" leaves nothing behind for the next attempt.
        engine.discard()
        XCTAssertEqual(engine.state, .idle)
        XCTAssertNil(engine.problem)
        XCTAssertFalse(engine.isBlocked)
        source.problemOnStart = nil
        engine.start(source: source, sport: .ski, map: nil)
        XCTAssertFalse(engine.isBlocked)
        engine.discard()
    }

    /// The status the live screen shows agrees with the speed beside it.
    func testLiveStatusAgreesWithTheSpeedShown() {
        let engine = RecordingEngine()
        let source = ScriptedSource()
        let map = SkiDaySimulator.testHill()
        var sim = SkiDaySimulator(map: map, seed: 21, options: .init(interval: 2, length: 3600, skill: 0.6, lunch: false, heartRate: false))
        let pts = sim.generate(start: Date(timeIntervalSince1970: 1_706_196_100))
        engine.start(source: source, sport: .ski, map: map)
        var moving = 0, still = 0
        for p in pts {
            source.onPoint?(p)
            if engine.currentSpeed < 0.8 {
                still += 1
                XCTAssertEqual(engine.currentKind, .idle, "\(engine.currentSpeed) m/s is standing, whatever the segments say")
                XCTAssertNil(engine.currentName)
            } else if engine.currentKind != .idle {
                moving += 1
            }
            if let name = engine.currentName { XCTAssertEqual(name, engine.currentSegment?.name) }
        }
        XCTAssertGreaterThan(still, 20)
        XCTAssertGreaterThan(moving, 200)
        engine.discard()
    }

    /// Once the live screen has named the run in progress, the name stays for the rest of that run and is on the
    /// saved day. Uses the bundled demo map, where a later pass over a longer run sometimes cannot place it.
    func testANameShownLiveStaysAndIsSaved() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "demo_resort_map", withExtension: "json"))
        var map = try JSONDecoder().decode(ResortMap.self, from: Data(contentsOf: url))
        map.orient()
        var sim = SkiDaySimulator(map: map, seed: 5, options: .init(interval: 2, length: 3 * 3600, skill: 0.65, lunch: false))
        let pts = sim.generate(start: Date(timeIntervalSince1970: 1_706_196_100))
        let engine = RecordingEngine()
        let source = ScriptedSource()
        engine.start(source: source, sport: .ski, map: map)
        /// When each run that has been shown with a name began.
        var namedRuns: [TimeInterval: String] = [:]
        var vanished = 0
        for p in pts.prefix(2400) {
            source.onPoint?(p)
            guard let seg = engine.currentSegment, seg.kind == .run else { continue }
            if let name = seg.name { namedRuns[seg.startTime] = name } else if namedRuns[seg.startTime] != nil { vanished += 1 }
        }
        XCTAssertGreaterThan(namedRuns.count, 3)
        XCTAssertEqual(vanished, 0, "a run lost the name the live screen had been showing")
        let last = try XCTUnwrap(engine.currentSegment)
        let saved = try XCTUnwrap(engine.finish(resort: nil)).0
        for run in saved.segments where run.kind == .run && namedRuns[run.startTime] != nil {
            XCTAssertNotNil(run.name, "the saved day dropped \(namedRuns[run.startTime] ?? "")")
        }
        if last.kind == .run, last.name != nil {
            XCTAssertNotNil(saved.segments.last { $0.kind == .run && $0.startTime < last.endTime && $0.endTime > last.startTime }?.name)
        }
    }

    /// Nothing is behind a paywall: every feature, 3D included, is available with no purchase and no testing unlock.
    func testEveryFeatureIsFree() {
        let model = AppModel()
        model.entitlements.testingOverride = .free
        for feature in Feature.allCases {
            XCTAssertTrue(model.entitlements.has(feature), feature.title)
            var ran = false
            model.gate(feature) { ran = true }
            XCTAssertTrue(ran, feature.title)
        }
        XCTAssertNil(model.paywall)
    }
}
