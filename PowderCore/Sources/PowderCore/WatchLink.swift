import Foundation

/// What the phone tells the watch about the recording in progress. The phone is the recorder; the watch shows this,
/// and adds heart rate and energy from its own sensors.
struct WatchStatus: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable { case idle, recording, paused }
    enum Ended: String, Codable, Sendable { case saved, discarded, tooShort }

    var phase: Phase = .idle
    var sport: Sport = .ski
    /// The phone is playing back a simulated day, so nothing here is worth a workout on the watch.
    var simulated = false
    var metric = true
    /// When the recording began, which also tells one recording from the next.
    var startedAt: TimeInterval?
    var elapsed: TimeInterval = 0
    /// Metres per second.
    var speed = 0.0
    var topSpeed = 0.0
    /// Metres descended on runs.
    var vertical = 0.0
    /// Metres travelled on runs.
    var distance = 0.0
    var altitude = 0.0
    var runs = 0
    var lifts = 0
    var kind: SegmentKind = .idle
    /// Name of the trail or lift the rider is on, when the phone has matched one.
    var segmentName: String?
    /// False until the phone has a first position.
    var hasFix = false
    var problem: String?
    /// Set on the idle status that closes a recording; the numbers above are then the day's totals.
    var ended: Ended?
    /// The phone's clock when this was built, used to drop stale and out-of-order updates.
    var sentAt: TimeInterval = 0

    /// One line saying what the rider is doing, as the watch shows it.
    var headline: String {
        switch phase {
        case .idle: return "Ready"
        case .paused: return "Paused"
        case .recording:
            if !hasFix { return problem == nil ? "Waiting for iPhone GPS" : "Check iPhone" }
            switch kind {
            case .run: return segmentName ?? "On a run"
            case .lift: return segmentName ?? "On a lift"
            case .idle: return "Standing by"
            }
        }
    }

    /// Whether a change from `old` is worth sending straight away instead of waiting for the next regular update.
    func differsMeaningfully(from old: WatchStatus) -> Bool {
        phase != old.phase || kind != old.kind || runs != old.runs || lifts != old.lifts || problem != old.problem || ended != old.ended
            || hasFix != old.hasFix || segmentName != old.segmentName || sport != old.sport || metric != old.metric || simulated != old.simulated
    }
}

/// Something the rider asked for on the watch.
struct WatchCommand: Codable, Equatable, Sendable {
    enum Action: String, Codable, Sendable { case start, pause, resume, finish, discard, refresh }
    var action: Action
}

/// A reading from the watch's sensors while its workout is running.
struct WatchHeart: Codable, Equatable, Sendable {
    /// Seconds since the reference date, on the watch's clock.
    var t: TimeInterval
    var bpm: Double
    /// Active energy the watch has measured since the workout began, in kilocalories.
    var kcal: Double?
}

/// Everything that travels between the phone and the watch.
enum WatchMessage: Equatable, Sendable {
    case status(WatchStatus)
    case command(WatchCommand)
    case heart(WatchHeart)

    static let version = 1

    private var kind: String {
        switch self {
        case .status: "status"
        case .command: "command"
        case .heart: "heart"
        }
    }

    /// The form WatchConnectivity carries: property-list values only.
    var dictionary: [String: Any] {
        let enc = JSONEncoder()
        let body: Data? = switch self {
        case .status(let s): try? enc.encode(s)
        case .command(let c): try? enc.encode(c)
        case .heart(let h): try? enc.encode(h)
        }
        return ["v": Self.version, "kind": kind, "body": body ?? Data()]
    }

    /// Nil for anything this version does not understand, so a newer app on the other side cannot crash this one.
    init?(dictionary: [String: Any]) {
        guard let kind = dictionary["kind"] as? String, let body = dictionary["body"] as? Data else { return nil }
        let dec = JSONDecoder()
        switch kind {
        case "status": guard let s = try? dec.decode(WatchStatus.self, from: body) else { return nil }; self = .status(s)
        case "command": guard let c = try? dec.decode(WatchCommand.self, from: body) else { return nil }; self = .command(c)
        case "heart": guard let h = try? dec.decode(WatchHeart.self, from: body) else { return nil }; self = .heart(h)
        default: return nil
        }
    }
}

/// The watch's side of the arrangement, kept free of HealthKit so it can be tested on the Mac.
enum WatchWorkout {
    enum State: Equatable, Sendable { case none, running, paused }
    enum Step: Equatable, Sendable { case none, start(Sport), pause, resume, end }

    /// A status older than this says nothing reliable about what the phone is doing now.
    static let staleAfter: TimeInterval = 120

    /// What the watch's workout should do so that it follows the phone's recording.
    static func step(workout: State, status: WatchStatus) -> Step {
        switch (status.phase, workout) {
        case (.recording, .none): status.simulated ? .none : .start(status.sport)
        case (.recording, .paused): .resume
        case (.paused, .running): .pause
        case (.idle, .running), (.idle, .paused): .end
        default: .none
        }
    }

    /// Whether a newly arrived status should replace the one being shown.
    static func accepts(_ new: WatchStatus, over current: WatchStatus) -> Bool { new.sentAt >= current.sentAt }

    /// A status left over from an earlier outing, e.g. read from the last context when the watch app opens the next day.
    static func isStale(_ status: WatchStatus, now: TimeInterval) -> Bool { status.phase != .idle && now - status.sentAt > staleAfter }
}
