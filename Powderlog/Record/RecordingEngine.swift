import Foundation
import Observation

/// Owns an in-progress recording: collects points, keeps live stats current, and produces the saved day.
@Observable
final class RecordingEngine {
    enum State { case idle, recording, paused }

    private(set) var state: State = .idle
    private(set) var points: [TrackPoint] = []
    private(set) var segments: [Segment] = []
    private(set) var stats = DayStats()
    private(set) var problem: String?
    private(set) var isSimulated = false
    /// The track thinned for drawing on the live map.
    private(set) var trail: [Coord] = []
    private(set) var startedAt: Date?
    var sport: Sport = .ski

    @ObservationIgnored private var source: LocationSource?
    @ObservationIgnored var map: ResortMap?
    @ObservationIgnored var weightKg = 75.0
    @ObservationIgnored private var sinceRecompute = 0
    /// Called whenever something a second screen would show has changed: a new point, or a start, pause or resume.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Latest heart-rate reading from Apple Health, stamped onto points as they arrive.
    private(set) var liveHeart: HeartSample?

    /// Beats per minute to show on screen, or nil once the last reading is stale.
    var currentHeartRate: Double? {
        guard let h = liveHeart, let p = points.last, p.t - h.t < 45 else { return nil }
        return h.bpm
    }

    func heartRate(_ sample: HeartSample) { liveHeart = sample }

    private var recoveryURL: URL { Disk.root.appendingPathComponent("in-progress.track") }

    var last: TrackPoint? { points.last }
    var currentKind: SegmentKind { segments.last?.kind ?? .idle }
    var currentSpeed: Double { max(0, last?.speed ?? 0) }
    var elapsed: TimeInterval { guard let a = points.first, let b = points.last else { return 0 }; return b.t - a.t }
    var currentSegment: Segment? { segments.last }
    var hasRecovery: Bool { state == .idle && FileManager.default.fileExists(atPath: recoveryURL.path) }

    func start(source: LocationSource, sport: Sport, map: ResortMap?) {
        guard state == .idle else { return }
        points = []; segments = []; stats = DayStats(); trail = []; liveHeart = nil
        self.sport = sport
        self.map = map
        self.source = source
        isSimulated = source.isSimulated
        startedAt = Date()
        source.onPoint = { [weak self] p in self?.ingest(p) }
        source.onProblem = { [weak self] p in self?.problem = p; self?.onChange?() }
        state = .recording
        source.start()
        onChange?()
    }

    func pause() {
        guard state == .recording else { return }
        source?.stop()
        state = .paused
        onChange?()
    }

    func resume() {
        guard state == .paused else { return }
        state = .recording
        source?.start()
        onChange?()
    }

    private func ingest(_ p: TrackPoint) {
        guard state == .recording else { return }
        if let l = points.last, p.t <= l.t { return }
        var p = p
        if p.hr == nil, let h = liveHeart, abs(p.t - h.t) < 20 { p.hr = h.bpm }
        points.append(p)
        if trail.isEmpty || Geo.distance(trail[trail.count - 1], p.coord) > 6 { trail.append(p.coord) }
        sinceRecompute += 1
        if sinceRecompute >= 6 || points.count < 6 {
            sinceRecompute = 0
            recompute()
        }
        if points.count % 90 == 0 { try? TrackCodec.encode(points).write(to: recoveryURL, options: .atomic) }
        onChange?()
    }

    private func recompute() {
        segments = Segmenter().segments(for: points, map: map)
        stats = Segmenter.dayStats(pts: points, segments: segments, weightKg: weightKg)
    }

    /// Stops and returns the finished day, or nil when nothing worth keeping was recorded.
    func finish(resort: Resort?) -> (Recording, [TrackPoint])? {
        source?.stop()
        source = nil
        state = .idle
        try? FileManager.default.removeItem(at: recoveryURL)
        defer { points = []; segments = []; trail = []; stats = DayStats(); startedAt = nil }
        guard points.count > 10 else { return nil }
        let rec = Segmenter().recording(
            from: points, sport: sport, resortID: resort?.id, resortName: resort?.name, map: map, source: isSimulated ? "demo" : "recorded", weightKg: weightKg)
        return (rec, points)
    }

    func discard() {
        source?.stop()
        source = nil
        state = .idle
        points = []; segments = []; trail = []; stats = DayStats()
        try? FileManager.default.removeItem(at: recoveryURL)
    }

    /// Points saved from a recording that was interrupted, e.g. by the app being terminated.
    func recoverInterrupted() -> [TrackPoint]? {
        guard let data = try? Data(contentsOf: recoveryURL) else { return nil }
        try? FileManager.default.removeItem(at: recoveryURL)
        let pts = TrackCodec.decode(data)
        return pts.count > 10 ? pts : nil
    }

    func dropRecovery() { try? FileManager.default.removeItem(at: recoveryURL) }
}
