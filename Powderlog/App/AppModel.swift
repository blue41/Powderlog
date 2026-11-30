import Foundation
import HealthKit
import Observation
import SwiftUI

/// Everything the screens share.
@Observable
final class AppModel {
    let settings = Settings()
    let log = LogStore()
    let library = LibraryStore()
    let resorts = ResortStore()
    let entitlements = Entitlements()
    let engine = RecordingEngine()
    let health = HealthService()
    let watch = WatchBridge()
    let friendsService: FriendsService = SimulatedFriends()
    let liftStatus: LiftStatusProvider = SimulatedLiftStatus()

    var seeding = false
    var tab = 0
    /// Set to show the paywall for a feature.
    var paywall: Feature?
    /// The day to open once a recording finishes.
    var justFinished: Recording?
    /// Result of the last file import, shown in an alert.
    var importMessage: String?

    /// Progress of a bulk Health job, shown on the Health screen.
    var healthProgress: (done: Int, total: Int)?
    /// Progress of a file import, in files.
    var importProgress: (done: Int, total: Int)?
    var healthMessage: String?
    /// Days with a Health save in flight, so two saves of one day cannot overlap and leave two workouts.
    @ObservationIgnored private var savingToHealth: Set<UUID> = []
    @ObservationIgnored private var namingTried: Set<UUID> = []
    /// Active energy the watch has measured during the recording in progress, in kilocalories.
    @ObservationIgnored private var watchEnergy: Double?
    /// Heart-rate readings the watch has sent during the recording in progress.
    @ObservationIgnored private var watchHeartReadings = 0

    var units: Units { settings.u }

    init() {
        migrateStoredDays()
        connectWatch()
    }

    func day(_ id: UUID) -> Recording? { log.recordings.first { $0.id == id } }

    /// Rebuilds a day's stats through the one shared path, so Health-derived energy, heart rate and links survive.
    func restat(_ rec: inout Recording, points: [TrackPoint]) { Segmenter.restat(&rec, points: points, profile: settings.profile) }

    /// Days stored before energy sources existed are brought up to date once.
    private func migrateStoredDays() {
        for old in log.recordings where old.energySource == nil {
            var rec = old
            let pts = log.points(for: rec.id)
            guard !pts.isEmpty else { continue }
            if rec.stats.avgHR != nil, rec.heartSource == nil { rec.heartSource = rec.source == "imported" ? "file" : "sample" }
            restat(&rec, points: pts)
            log.update(rec)
        }
    }

    /// Runs `action` when the rider has the feature, otherwise shows the paywall.
    func gate(_ feature: Feature, _ action: () -> Void) {
        if entitlements.has(feature) { action() } else { paywall = feature }
    }

    // MARK: Apple Watch

    private func connectWatch() {
        watch.onCommand = { [weak self] command in self?.handle(command) ?? WatchStatus() }
        watch.onHeart = { [weak self] reading in
            guard let self, engine.state != .idle, !engine.isSimulated else { return }
            engine.heartRate(HeartSample(t: reading.t, bpm: (reading.bpm * 10).rounded() / 10))
            watchHeartReadings += 1
            if let kcal = reading.kcal { watchEnergy = kcal }
        }
        engine.onChange = { [weak self] in
            guard let self else { return }
            watch.push(watchStatus())
        }
        watch.activate()
    }

    /// The recording as the watch should show it right now.
    func watchStatus() -> WatchStatus {
        var s = WatchStatus()
        s.sport = engine.state == .idle ? settings.sport : engine.sport
        s.metric = settings.units == .metric
        s.sentAt = Date().timeIntervalSinceReferenceDate
        guard engine.state != .idle else { return s }
        s.phase = engine.state == .paused ? .paused : .recording
        s.simulated = engine.isSimulated
        s.startedAt = engine.startedAt?.timeIntervalSinceReferenceDate
        s.elapsed = engine.elapsed
        s.speed = engine.state == .paused ? 0 : engine.currentSpeed
        s.topSpeed = engine.stats.topSpeed
        s.vertical = engine.stats.vertical
        s.distance = engine.stats.distance
        s.altitude = engine.last?.alt ?? 0
        s.runs = engine.stats.runs
        s.lifts = engine.stats.lifts
        s.kind = engine.currentKind
        s.segmentName = engine.currentKind == .idle ? nil : engine.currentSegment?.name
        s.hasFix = !engine.points.isEmpty
        s.problem = engine.problem
        return s
    }

    /// Carries out a button press on the watch and returns what the watch should show next.
    private func handle(_ command: WatchCommand) -> WatchStatus {
        switch command.action {
        case .start: if engine.state == .idle { startRecording(fromWatch: true) }
        case .pause: engine.pause()
        case .resume: engine.resume()
        case .finish: if engine.state != .idle { return finishRecording() }
        case .discard: if engine.state != .idle { return discardRecording() }
        case .refresh: break
        }
        return watchStatus()
    }

    // MARK: Recording

    /// `fromWatch` is true when the rider pressed Start on the watch, which is already starting its own workout.
    func startRecording(fromWatch: Bool = false) {
        watchEnergy = nil
        watchHeartReadings = 0
        engine.weightKg = settings.weightKg
        if settings.demoMode {
            let map = resorts.bundledDemoMap()
            var sim = SkiDaySimulator(map: map, seed: UInt64(Date().timeIntervalSinceReferenceDate), options: .init(interval: 2, length: 3 * 3600, skill: 0.65, lunch: false))
            let pts = sim.generate(start: Date())
            engine.start(source: ReplayLocationSource(points: pts), sport: settings.sport, map: map)
        } else {
            engine.start(source: DeviceLocationSource(), sport: settings.sport, map: nil)
            if settings.healthConnected, settings.readHealthVitals {
                health.startLiveHeartRate { [weak engine] sample in engine?.heartRate(sample) }
            }
            if !fromWatch { watch.launchWatchApp(for: settings.sport, store: health.store) }
        }
        watch.push(watchStatus(), force: true)
    }

    /// Tells the watch the recording is over. `last` is the status from just before it ended, so the watch can show the totals.
    private func closeOnWatch(_ last: WatchStatus, _ how: WatchStatus.Ended) -> WatchStatus {
        var s = last
        s.phase = .idle
        s.speed = 0
        s.ended = how
        s.sentAt = Date().timeIntervalSinceReferenceDate
        watch.push(s, force: true)
        return s
    }

    @discardableResult
    func discardRecording() -> WatchStatus {
        let last = watchStatus()
        health.stopLiveHeartRate()
        engine.discard()
        return closeOnWatch(last, .discarded)
    }

    @discardableResult
    func finishRecording() -> WatchStatus {
        let last = watchStatus()
        var resort: Resort?
        if engine.isSimulated {
            resort = resorts.demoResort
        } else if let first = engine.points.first {
            resort = resorts.nearest(to: first.coord)
            engine.map = resort.flatMap { resorts.cachedMap($0.id) }
        }
        health.stopLiveHeartRate()
        guard let finished = engine.finish(resort: resort) else { return closeOnWatch(last, .tooShort) }
        var rec = finished.0
        let pts = finished.1
        if rec.stats.avgHR != nil { rec.heartSource = rec.source == "demo" ? "sample" : watchHeartReadings > 0 ? "watch" : "health" }
        // The watch measured this during its workout and has already put it in Health, so it counts as measured
        // straight away instead of waiting for Health to pass it to the phone.
        if rec.source == "recorded", let kcal = watchEnergy, kcal > 1 { rec.healthEnergy = kcal }
        restat(&rec, points: pts)
        log.add(rec, points: pts)
        justFinished = rec
        let id = rec.id
        if rec.source == "recorded" {
            Task { @MainActor in
                // Read first, so the workout that gets written knows whether a watch already measured the energy.
                await pullVitals(id)
                if settings.saveToHealth { await saveToHealth(id, ask: false) }
            }
            nameRunsLater(id, resort: resort)
        }
        var closing = last
        closing.runs = rec.stats.runs
        closing.lifts = rec.stats.lifts
        closing.vertical = rec.stats.vertical
        closing.distance = rec.stats.distance
        closing.topSpeed = rec.stats.topSpeed
        closing.elapsed = rec.end.timeIntervalSince(rec.start)
        return closeOnWatch(closing, .saved)
    }

    /// Gives a day's runs and lifts their names if an earlier attempt could not, e.g. because the trail map
    /// download failed while a season was being imported. Tried once per day per launch.
    @MainActor
    func ensureNamed(_ id: UUID) async {
        guard let rec = day(id), let resort = resorts.resort(rec.resortID), !rec.segments.contains(where: { $0.name != nil }),
              rec.segments.contains(where: { $0.kind == .run }), namingTried.insert(id).inserted else { return }
        guard let map = try? await resorts.map(for: resort) else { namingTried.remove(id); return }
        rematch(id, map: map)
    }

    /// Fetches the trail map in the background so runs can be named next time the day is opened.
    func nameRunsLater(_ id: UUID, resort: Resort?) {
        guard let resort, resorts.cachedMap(resort.id) == nil else { return }
        Task { @MainActor in
            guard let map = try? await resorts.map(for: resort) else { return }
            rematch(id, map: map)
        }
    }

    /// Re-runs segmentation with a trail map so runs and lifts pick up names.
    func rematch(_ id: UUID, map: ResortMap) {
        guard var rec = log.recordings.first(where: { $0.id == id }) else { return }
        let pts = log.points(for: id)
        // Runs and lifts taken from another app's file keep their boundaries; only their names change.
        rec.segments = rec.segmentSource == nil ? Segmenter().segments(for: pts, map: map) : Segmenter.named(rec.segments, pts: pts, map: map)
        restat(&rec, points: pts)
        log.update(rec)
        // The workout in Health carries one segment per run, so it has to follow.
        if rec.healthWorkoutID != nil { Task { @MainActor in await saveToHealth(id, ask: false, force: true) } }
    }

    func recoverInterrupted() {
        guard let pts = engine.recoverInterrupted() else { return }
        let resort = pts.first.flatMap { resorts.nearest(to: $0.coord) }
        let map = resort.flatMap { resorts.cachedMap($0.id) }
        var rec = Segmenter().recording(from: pts, sport: settings.sport, resortID: resort?.id, resortName: resort?.name, map: map, weightKg: settings.weightKg)
        if rec.stats.avgHR != nil { rec.heartSource = "health" }
        restat(&rec, points: pts)
        log.add(rec, points: pts)
        justFinished = rec
        let id = rec.id
        Task { @MainActor in await pullVitals(id) }
    }

    // MARK: Sample data

    /// Fills the logbook with simulated days across this season and last, so every screen has data.
    @MainActor
    func seedSampleSeason() async {
        guard !seeding else { return }
        seeding = true
        defer { seeding = false }
        let map = resorts.bundledDemoMap()
        let resort = resorts.demoResort
        let weight = settings.weightKg
        let profile = settings.profile
        let sport = settings.sport
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        // Days ago, and how hard the rider went. Older entries land in last season.
        let plan: [(Int, Double, Double)] = [
            (1, 0.70, 4.6), (2, 0.60, 3.2), (8, 0.72, 5.0), (15, 0.55, 3.8), (22, 0.62, 2.6),
            (255, 0.66, 4.8), (262, 0.60, 4.1), (276, 0.58, 5.2), (290, 0.55, 3.4), (304, 0.52, 4.4), (318, 0.50, 3.0), (332, 0.46, 3.6), (346, 0.42, 2.8),
        ]
        let made: [(Recording, [TrackPoint])] = await Task.detached(priority: .userInitiated) {
            plan.enumerated().map { i, p in
                let (ago, skill, hours) = p
                let start = cal.date(byAdding: .day, value: -ago, to: today)!.addingTimeInterval(9 * 3600 + Double(i % 4) * 900)
                var sim = SkiDaySimulator(map: map, seed: UInt64(1000 + i * 37), options: .init(interval: 3, length: hours * 3600, skill: skill))
                let pts = sim.generate(start: start)
                var rec = Segmenter().recording(from: pts, sport: sport, resortID: resort.id, resortName: resort.name, map: map, source: "sample", weightKg: weight)
                rec.conditions = [["Powder"], ["Groomed"], ["Packed powder", "Bluebird"], ["Variable"], ["Hardpack"]][i % 5]
                rec.heartSource = "sample"
                Segmenter.restat(&rec, points: pts, profile: profile)
                return (rec, pts)
            }
        }.value
        for (rec, pts) in made { log.add(rec, points: pts) }
    }

    // MARK: Import and export

    /// Writes a day to a GPX file in the temporary directory and returns its location.
    func exportGPX(_ rec: Recording) -> URL? {
        let pts = log.points(for: rec.id)
        guard !pts.isEmpty else { return nil }
        let name = "\(rec.displayName) \(rec.start.formatted(.iso8601.year().month().day()))"
        let safe = name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).gpx")
        do {
            try GPX.export(points: pts, name: name).write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch { return nil }
    }

    // MARK: Apple Health

    /// Shows the Health permission sheet if needed and loads what Health knows about the rider.
    @MainActor @discardableResult
    func connectHealth() async -> Bool {
        let ok = await health.requestAccess()
        if ok {
            settings.healthConnected = true
            await refreshHealthProfile()
        }
        return ok
    }

    /// True when Health can be used right now without putting a permission sheet in front of the rider.
    @MainActor
    private func healthReadyQuietly() async -> Bool {
        guard settings.healthConnected, health.available else { return false }
        return !(await health.needsPrompt())
    }

    @MainActor
    func refreshHealthProfile() async {
        guard settings.healthConnected, settings.useHealthProfile else { return }
        let before = settings.profile.maxHR
        let p = await health.loadProfile()
        // An empty answer can mean reading was turned off; keep what was known rather than forgetting it.
        if !p.isEmpty || settings.healthProfile == nil { settings.healthProfile = p }
        if settings.profile.maxHR != before { rezoneAll() }
    }

    /// Recomputes time in heart-rate zones for every day, after the rider's maximum changes.
    func rezoneAll() {
        let maxHR = settings.profile.maxHR
        for old in log.recordings where old.stats.avgHR != nil {
            var rec = old
            rec.zoneSeconds = HeartRate.zones(points: log.points(for: rec.id), maxHR: maxHR)
            log.update(rec)
        }
    }

    /// Reads heart rate and measured energy for a day from Health and folds them in. Watch data often reaches the phone
    /// hours after the day ends, so this runs when a day is finished and again whenever it is opened.
    /// Returns a line describing what was found when something changed.
    @MainActor @discardableResult
    func pullVitals(_ id: UUID, force: Bool = false) async -> String? {
        guard settings.readHealthVitals, let before = day(id), force || ["recorded", "imported", "health"].contains(before.source) else { return nil }
        guard await healthReadyQuietly() else { return nil }
        if !force, let checked = before.healthCheckedAt {
            if Date().timeIntervalSince(checked) < 120 { return nil }
            // Two days after the day ended, anything a watch had has long since synced.
            if checked.timeIntervalSince(before.end) > 2 * 86400 { return nil }
        }
        let vitals = await health.vitals(from: before.start, to: before.end)
        guard var rec = day(id) else { return nil }
        var pts = log.points(for: id)
        var found: [String] = []
        var pointsChanged = false
        /// The day's heart rate, and with it its energy figure, came straight from the watch while recording.
        let live = rec.heartSource == "watch"

        // Heart rate that came inside a file belongs to that track; Health's is only used when the day has none of its own.
        if !vitals.heart.isEmpty, rec.heartSource != "file" {
            // Workouts give a reading every few seconds, background readings one every several minutes. Bridge accordingly.
            let gaps = zip(vitals.heart.dropFirst(), vitals.heart).map { $0.t - $1.t }.sorted()
            let median = gaps.isEmpty ? 5 : gaps[gaps.count / 2]
            // A day with readings straight from the watch already has the best there is; Health, which holds only part
            // of the same data until the watch has synced, fills any gaps and replaces nothing.
            let merged = HeartRate.merge(vitals.heart, into: pts, maxGap: min(420, max(90, median * 2.5)), preferExisting: live)
            if merged.matched > 0, merged.points != pts {
                pts = merged.points
                if !live { rec.heartSource = "health" }
                pointsChanged = true
                found.append("heart rate")
            }
        }
        // A watch hands its samples to the phone over minutes or hours, so on a day the watch reported on itself a total
        // smaller than its own figure means the sync is still under way, and the larger figure stands.
        if let kcal = vitals.activeEnergy, rec.healthEnergy.map({ live ? kcal - $0 > 0.5 : abs($0 - kcal) > 0.5 }) ?? true {
            rec.healthEnergy = kcal
            found.append("energy from \(vitals.energySourceName ?? "another device")")
        }
        rec.healthCheckedAt = Date()
        restat(&rec, points: pts)
        if pointsChanged { log.replace(rec, points: pts) } else { log.update(rec) }
        guard !found.isEmpty else { return nil }
        // Our workout in Health was written before this arrived, so bring it into line.
        if rec.healthWorkoutID != nil { await saveToHealth(id, ask: false, force: true) }
        return "Added " + found.joined(separator: " and ") + " from Apple Health."
    }

    /// Saves or updates a day's workout in Health. `ask` allows the permission sheet; background saves pass false.
    @MainActor @discardableResult
    func saveToHealth(_ id: UUID, ask: Bool = true, force: Bool = false) async -> HealthService.SaveResult {
        guard let rec = day(id) else { return .failed("That day is gone.") }
        if ask { guard await connectHealth() else { return .failed(health.lastResult ?? "Health is unavailable.") } } else {
            guard await healthReadyQuietly() else { return .notAllowed }
        }
        guard savingToHealth.insert(id).inserted else { return .failed("Already saving this day.") }
        defer { savingToHealth.remove(id) }
        let result = await health.save(rec, points: log.points(for: id), force: force)
        if case .saved(let workout) = result, var now = day(id) {
            now.healthWorkoutID = workout
            now.healthSavedAt = Date()
            log.update(now)
        }
        return result
    }

    @MainActor
    func removeFromHealth(_ id: UUID) async {
        guard let rec = day(id) else { return }
        await health.remove(rec)
        if var now = day(id) {
            now.healthWorkoutID = nil
            now.healthSavedAt = nil
            log.update(now)
        }
    }

    /// Deletes days, taking the workouts this app saved for them out of Health as well.
    func deleteDays(_ recs: [Recording]) {
        let linked = recs.filter { $0.healthWorkoutID != nil }
        // A deleted day that came from someone else's workout stays deleted: remember the workout so imports skip it.
        settings.dismissedHealthWorkouts.formUnion(recs.compactMap { $0.healthImportedFrom?.uuidString })
        for r in recs { log.delete(r.id) }
        if !linked.isEmpty { Task { @MainActor in for r in linked { await health.remove(r) } } }
    }

    /// Saves every day that is not in Health yet.
    @MainActor
    func saveAllToHealth() async {
        guard healthProgress == nil, await connectHealth() else { return }
        let todo = log.recordings.filter { $0.healthWorkoutID == nil && $0.healthImportedFrom == nil && $0.source != "demo" && $0.source != "sample" }
        guard !todo.isEmpty else { healthMessage = "Every day is already in Apple Health."; return }
        healthProgress = (0, todo.count)
        defer { healthProgress = nil }
        var saved = 0, there = 0, failed = 0
        for (i, rec) in todo.enumerated() {
            switch await saveToHealth(rec.id, ask: false) {
            case .saved: saved += 1
            case .alreadyInHealth: there += 1
            default: failed += 1
            }
            healthProgress = (i + 1, todo.count)
        }
        var parts = ["Saved \(saved) day\(saved == 1 ? "" : "s")"]
        if there > 0 { parts.append("\(there) left alone because a watch or another app already recorded them") }
        if failed > 0 { parts.append("\(failed) could not be saved") }
        healthMessage = parts.joined(separator: "; ") + "."
    }

    /// Turns ski, snowboard and nordic workouts in Health into days. Workouts this app wrote come back as the days they
    /// were, which makes Health a backup; anything already in the logbook is left alone.
    @MainActor @discardableResult
    func importFromHealth(all: Bool, ask: Bool = true) async -> String {
        guard healthProgress == nil else { return "" }
        if ask { guard await connectHealth() else { return health.lastResult ?? "Apple Health is unavailable." } } else {
            guard await healthReadyQuietly() else { return "" }
        }
        let checkedAt = Date()
        // A watch can hand over a workout days after it ended, so look back past the last check; known workouts are skipped below.
        let workouts = await health.snowWorkouts(since: all ? nil : settings.lastHealthImport?.addingTimeInterval(-4 * 86400))
        var added = 0, restored = 0, noRoute = 0, known = 0, dismissed = 0
        healthProgress = (0, workouts.count)
        defer { healthProgress = nil }
        for (i, w) in workouts.enumerated() {
            defer { healthProgress = (i + 1, workouts.count) }
            let recs = log.recordings
            if recs.contains(where: { $0.healthWorkoutID == w.uuid || $0.healthImportedFrom == w.uuid }) { known += 1; continue }
            if settings.dismissedHealthWorkouts.contains(w.uuid.uuidString) { dismissed += 1; continue }
            let ours = health.isOurs(w)
            let external = (w.metadata?[HKMetadataKeyExternalUUID] as? String).flatMap(UUID.init(uuidString:))
            if ours, let external, var mine = day(external) {
                // The day is here but lost its link, e.g. after restoring the app's data. Reconnect it.
                mine.healthWorkoutID = w.uuid
                log.update(mine)
                known += 1
                continue
            }
            // A day the phone recorded while a watch recorded the same outing: keep ours, its vitals come in separately.
            if !days(overlapping: w.startDate, w.endDate).isEmpty { known += 1; continue }
            guard let loaded = await health.load(w) else { noRoute += 1; continue }
            let resort = resorts.nearest(to: loaded.points[0].coord)
            let map = resort.flatMap { resorts.cachedMap($0.id) }
            var rec = Segmenter().recording(
                from: loaded.points, sport: loaded.sport, resortID: resort?.id, resortName: resort?.name, map: map, source: loaded.ours ? "recorded" : "health",
                weightKg: settings.profile.weightKg, id: loaded.ours ? loaded.externalID ?? UUID() : UUID())
            var pts = loaded.points
            if loaded.ours {
                rec.healthWorkoutID = loaded.id
                rec.title = loaded.title
                rec.notes = loaded.notes ?? ""
                rec.conditions = loaded.conditions
                restored += 1
            } else {
                rec.healthImportedFrom = loaded.id
                rec.healthSourceName = loaded.sourceName
                rec.healthEnergy = loaded.activeEnergy
                added += 1
            }
            if settings.readHealthVitals {
                let vitals = await health.vitals(from: rec.start, to: rec.end)
                let merged = HeartRate.merge(vitals.heart, into: pts)
                if merged.matched > 0 { pts = merged.points; rec.heartSource = "health" }
                if rec.healthEnergy == nil { rec.healthEnergy = vitals.activeEnergy }
                rec.healthCheckedAt = Date()
            }
            restat(&rec, points: pts)
            log.add(rec, points: pts)
            nameRunsLater(rec.id, resort: resort)
        }
        settings.lastHealthImport = checkedAt
        var parts: [String] = []
        if added > 0 { parts.append("Imported \(added) day\(added == 1 ? "" : "s") from Apple Health") }
        if restored > 0 { parts.append("restored \(restored) of your own") }
        if noRoute > 0 { parts.append("\(noRoute) skipped because \(noRoute == 1 ? "it has" : "they have") no route") }
        if dismissed > 0, ask { parts.append("\(dismissed) left out because you deleted \(dismissed == 1 ? "that day" : "those days")") }
        if parts.isEmpty { return known > 0 ? "Nothing new. \(known) workout\(known == 1 ? " is" : "s are") already in your logbook." : "No ski or snowboard workouts found in Apple Health." }
        let text = parts.joined(separator: ", ") + "."
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Runs when the app comes to the front: refresh the profile and pick up workouts recorded since last time.
    @MainActor
    func healthForeground() async {
        health.refreshAccess()
        guard await healthReadyQuietly() else { return }
        await refreshHealthProfile()
        guard engine.state == .idle else { return }
        // Recent days get another look for watch data, so an estimate already saved to Health is replaced without the day being opened.
        for rec in log.recordings where Date().timeIntervalSince(rec.end) < 2 * 86400 { await pullVitals(rec.id) }
        guard settings.importHealthWorkouts else { return }
        let text = await importFromHealth(all: settings.lastHealthImport == nil, ask: false)
        if text.hasPrefix("Imported") || text.hasPrefix("Restored") { importMessage = text }
    }
}
