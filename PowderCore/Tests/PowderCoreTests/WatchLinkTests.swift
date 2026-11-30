import XCTest

@testable import PowderCore

final class WatchLinkTests: XCTestCase {
    func liveStatus() -> WatchStatus {
        WatchStatus(
            phase: .recording, sport: .snowboard, simulated: false, metric: false, startedAt: 800_000_000, elapsed: 754, speed: 14.2, topSpeed: 21.7,
            vertical: 1820, distance: 9400, altitude: 1650, runs: 4, lifts: 5, kind: .run, segmentName: "Slash", hasFix: true, problem: nil, ended: nil,
            sentAt: 800_000_754)
    }

    func testEveryMessageSurvivesTheTrip() throws {
        let messages: [WatchMessage] = [
            .status(liveStatus()), .status(WatchStatus()), .command(WatchCommand(action: .finish)), .heart(WatchHeart(t: 800_000_100, bpm: 142, kcal: 311.5)),
            .heart(WatchHeart(t: 1, bpm: 60, kcal: nil)),
        ]
        for m in messages {
            let dict = m.dictionary
            // WatchConnectivity only carries property-list values.
            XCTAssertTrue(PropertyListSerialization.propertyList(dict, isValidFor: .binary), "\(m)")
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
            let back = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
            XCTAssertEqual(WatchMessage(dictionary: back), m)
        }
    }

    func testUnknownOrBrokenMessagesAreIgnored() {
        XCTAssertNil(WatchMessage(dictionary: [:]))
        XCTAssertNil(WatchMessage(dictionary: ["kind": "status"]))
        XCTAssertNil(WatchMessage(dictionary: ["kind": "status", "body": Data("not json".utf8)]))
        XCTAssertNil(WatchMessage(dictionary: ["kind": "teleport", "body": Data("{}".utf8)]))
        XCTAssertNil(WatchMessage(dictionary: ["kind": "command", "body": Data(#"{"action":"selfDestruct"}"#.utf8)]))
    }

    func testWorkoutFollowsThePhone() {
        var s = liveStatus()
        XCTAssertEqual(WatchWorkout.step(workout: .none, status: s), .start(.snowboard))
        XCTAssertEqual(WatchWorkout.step(workout: .running, status: s), .none)
        XCTAssertEqual(WatchWorkout.step(workout: .paused, status: s), .resume)
        s.phase = .paused
        XCTAssertEqual(WatchWorkout.step(workout: .running, status: s), .pause)
        XCTAssertEqual(WatchWorkout.step(workout: .paused, status: s), .none)
        XCTAssertEqual(WatchWorkout.step(workout: .none, status: s), .none, "a paused recording is not a reason to start a workout")
        s.phase = .idle
        XCTAssertEqual(WatchWorkout.step(workout: .running, status: s), .end)
        XCTAssertEqual(WatchWorkout.step(workout: .paused, status: s), .end)
        XCTAssertEqual(WatchWorkout.step(workout: .none, status: s), .none)
    }

    func testSimulatedDaysNeverStartAWorkout() {
        var s = liveStatus()
        s.simulated = true
        XCTAssertEqual(WatchWorkout.step(workout: .none, status: s), .none)
        // One that is somehow running still ends with the recording.
        s.phase = .idle
        XCTAssertEqual(WatchWorkout.step(workout: .running, status: s), .end)
    }

    func testOrderingAndStaleness() {
        let now = liveStatus()
        var older = now
        older.sentAt -= 5
        XCTAssertTrue(WatchWorkout.accepts(now, over: older))
        XCTAssertFalse(WatchWorkout.accepts(older, over: now))
        XCTAssertTrue(WatchWorkout.accepts(now, over: WatchStatus()), "anything beats the empty starting status")

        XCTAssertFalse(WatchWorkout.isStale(now, now: now.sentAt + 30))
        XCTAssertTrue(WatchWorkout.isStale(now, now: now.sentAt + 600))
        var idle = WatchStatus()
        idle.sentAt = now.sentAt
        XCTAssertFalse(WatchWorkout.isStale(idle, now: now.sentAt + 86400), "an old idle status is still true")
    }

    func testHeadlines() {
        var s = liveStatus()
        XCTAssertEqual(s.headline, "Slash")
        s.segmentName = nil
        XCTAssertEqual(s.headline, "On a run")
        s.kind = .lift
        XCTAssertEqual(s.headline, "On a lift")
        s.kind = .idle
        XCTAssertEqual(s.headline, "Standing by")
        s.hasFix = false
        XCTAssertEqual(s.headline, "Waiting for iPhone GPS")
        s.problem = "Location access is off."
        XCTAssertEqual(s.headline, "Check iPhone")
        s.phase = .paused
        XCTAssertEqual(s.headline, "Paused")
        XCTAssertEqual(WatchStatus().headline, "Ready")
    }

    func testOnlyMeaningfulChangesJumpTheQueue() {
        let a = liveStatus()
        var b = a
        b.speed = 3; b.elapsed += 2; b.vertical += 12; b.sentAt += 2
        XCTAssertFalse(b.differsMeaningfully(from: a))
        b.runs += 1
        XCTAssertTrue(b.differsMeaningfully(from: a))
        var c = a
        c.phase = .paused
        XCTAssertTrue(c.differsMeaningfully(from: a))
        var d = a
        d.ended = .saved
        XCTAssertTrue(d.differsMeaningfully(from: a))
    }
}
