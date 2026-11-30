import CoreLocation
import Foundation
import HealthKit
import Observation

/// What Apple Health knows about the rider. Any field can be missing, and Health never says whether that is
/// because nothing is recorded or because reading was not allowed.
struct HealthProfile: Codable, Equatable {
    var weightKg: Double?
    var age: Int?
    var sex: BodyProfile.Sex?
    var restingHR: Double?
    var fetchedAt = Date()

    var isEmpty: Bool { weightKg == nil && age == nil && sex == nil && restingHR == nil }
}

/// Heart rate and active energy that other devices recorded during a time window.
struct HealthVitals {
    var heart: [HeartSample] = []
    var activeEnergy: Double?
    var energySourceName: String?
}

/// A workout as it reads back from Apple Health.
struct HealthWorkoutSummary: Codable, Equatable {
    var id: UUID
    var sourceName: String
    var activity: String
    var start: Date
    var end: Date
    /// Segment events, one per run.
    var runs: Int
    var distance: Double
    var energy: Double
    var routePoints: Int
    var elevationDescended: Double?
    var externalID: String?
}

/// A snow workout in Health that this app did not write.
struct ForeignWorkout: Equatable {
    var id: UUID
    var sourceName: String
    var start: Date
    var end: Date
}

/// A workout read from Health with its route, ready to become a day in the logbook.
struct LoadedWorkout {
    var id: UUID
    /// True when this app wrote the workout, so it can be restored as an ordinary day.
    var ours: Bool
    var externalID: UUID?
    var sourceName: String
    var sport: Sport
    var start: Date
    var end: Date
    var points: [TrackPoint]
    var activeEnergy: Double?
    /// The rider's own title, notes and conditions, kept with workouts this app wrote so a restore brings them back.
    var title: String?
    var notes: String?
    var conditions: [String] = []
}

/// Two-way bridge to Apple Health: writes days as workouts, and reads heart rate, energy, body measurements
/// and workouts that a watch or another app recorded.
@Observable
final class HealthService {
    enum Access { case unavailable, notAsked, allowed, denied }

    enum SaveResult: Equatable {
        case saved(UUID)
        /// Another app or a watch already recorded a workout for this time.
        case alreadyInHealth(ForeignWorkout)
        case notAllowed
        /// The day came from Health in the first place.
        case notOurs
        case failed(String)
    }

    let store = HKHealthStore()
    private(set) var access: Access = .notAsked
    private(set) var lastResult: String?
    /// Most recent reading while a recording is running.
    private(set) var liveHeartRate: HeartSample?
    @ObservationIgnored private var liveTask: Task<Void, Never>?

    /// Marks objects written by the DEBUG self-test so they can stand in for another app's data.
    static let seedKey = "PowderlogSeed"
    static let titleKey = "PowderlogTitle"
    static let notesKey = "PowderlogNotes"
    static let conditionsKey = "PowderlogConditions"

    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    init() { refreshAccess() }

    // MARK: Types

    static let heartRate = HKQuantityType(.heartRate)
    static let energy = HKQuantityType(.activeEnergyBurned)
    static let downhillDistance = HKQuantityType(.distanceDownhillSnowSports)
    static let bpm = HKUnit.count().unitDivided(by: .minute())
    static let snowActivities: [HKWorkoutActivityType] = [.downhillSkiing, .snowboarding, .crossCountrySkiing, .snowSports]

    /// The distance type Health expects for a sport, or nil when this iOS has none for it.
    static func distanceType(for sport: Sport) -> HKQuantityType? {
        guard sport == .nordic else { return downhillDistance }
        if #available(iOS 18.0, *) { return HKQuantityType(.distanceCrossCountrySkiing) }
        return nil
    }

    private var shareTypes: Set<HKSampleType> {
        var s: Set<HKSampleType> = [HKObjectType.workoutType(), HKSeriesType.workoutRoute(), Self.downhillDistance, Self.energy]
        if let nordic = Self.distanceType(for: .nordic) { s.insert(nordic) }
        #if DEBUG
            // Only the self-test writes these, to stand in for a watch.
            if UserDefaults.standard.string(forKey: "healthSelfTest") != nil { s.formUnion([Self.heartRate, HKQuantityType(.bodyMass)]) }
        #endif
        return s
    }

    private var readTypes: Set<HKObjectType> {
        var s: Set<HKObjectType> = [
            HKObjectType.workoutType(), HKSeriesType.workoutRoute(), Self.heartRate, HKQuantityType(.restingHeartRate), Self.energy, HKQuantityType(.bodyMass),
            Self.downhillDistance,
        ]
        if let nordic = Self.distanceType(for: .nordic) { s.insert(nordic) }
        for id in [HKCharacteristicTypeIdentifier.dateOfBirth, .biologicalSex] { if let t = HKObjectType.characteristicType(forIdentifier: id) { s.insert(t) } }
        return s
    }

    // MARK: Access

    /// Health only reveals whether writing is allowed, so that is what "connected" means here.
    func refreshAccess() {
        guard available else { access = .unavailable; return }
        switch store.authorizationStatus(for: HKObjectType.workoutType()) {
        case .sharingAuthorized: access = .allowed
        case .sharingDenied: access = .denied
        default: access = .notAsked
        }
    }

    /// True when asking would show the system sheet, i.e. there is something the rider has not been asked about yet.
    @MainActor
    func needsPrompt() async -> Bool {
        guard available else { return false }
        return (try? await store.statusForAuthorizationRequest(toShare: shareTypes, read: readTypes)) == .shouldRequest
    }

    /// Shows the Health permission sheet if anything is still unanswered. Returns false only when Health is unavailable or the request failed.
    @MainActor @discardableResult
    func requestAccess() async -> Bool {
        guard available else { lastResult = "Apple Health is not available on this device."; return false }
        do {
            try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
            refreshAccess()
            return true
        } catch {
            lastResult = "Health access failed: \(error.localizedDescription)"
            return false
        }
    }

    /// Whether this app wrote an object. Self-test objects count as someone else's.
    func isOurs(_ object: HKObject) -> Bool {
        guard object.sourceRevision.source == HKSource.default() else { return false }
        return (object.metadata?[Self.seedKey] as? Bool) != true
    }

    // MARK: Reading

    /// Weight, age, sex and resting heart rate, whichever Health will give.
    @MainActor
    func loadProfile() async -> HealthProfile {
        var p = HealthProfile()
        guard available else { return p }
        if let dob = try? store.dateOfBirthComponents(), let date = Calendar.current.date(from: dob) {
            p.age = Calendar.current.dateComponents([.year], from: date, to: Date()).year
        }
        switch (try? store.biologicalSex())?.biologicalSex {
        case .female: p.sex = .female
        case .male: p.sex = .male
        case .other: p.sex = .other
        default: break
        }
        p.weightKg = await latest(HKQuantityType(.bodyMass), unit: .gramUnit(with: .kilo))
        p.restingHR = await latest(HKQuantityType(.restingHeartRate), unit: Self.bpm)
        return p
    }

    private func latest(_ type: HKQuantityType, unit: HKUnit) async -> Double? {
        let d = HKSampleQueryDescriptor(predicates: [.quantitySample(type: type)], sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
        return (try? await d.result(for: store))?.first?.quantity.doubleValue(for: unit)
    }

    /// Heart rate and measured active energy between two times, from sources other than this app.
    @MainActor
    func vitals(from start: Date, to end: Date) async -> HealthVitals {
        var v = HealthVitals()
        guard available else { return v }
        let window = HKQuery.predicateForSamples(withStart: start.addingTimeInterval(-60), end: end.addingTimeInterval(60), options: [])

        // A watch stores workout heart rate as series; this query unpacks them to individual readings.
        let series = HKQuantitySeriesSampleQueryDescriptor(predicate: .quantitySample(type: Self.heartRate, predicate: window), options: .orderByQuantitySampleStartDate)
        do {
            for try await r in series.results(for: store) {
                v.heart.append(HeartSample(t: r.dateInterval.start.timeIntervalSinceReferenceDate, bpm: r.quantity.doubleValue(for: Self.bpm)))
            }
        } catch {}
        v.heart.sort { $0.t < $1.t }

        // Energy: take one wearable's figure. The phone's own step-based figure is skipped because it badly undercounts skiing,
        // and this app's own samples are skipped so an estimate is never read back as a measurement.
        let strict = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let d = HKSampleQueryDescriptor(predicates: [.quantitySample(type: Self.energy, predicate: strict)], sortDescriptors: [SortDescriptor(\.startDate)])
        if let samples = try? await d.result(for: store) {
            var bySource: [String: (name: String, watch: Bool, kcal: Double)] = [:]
            for s in samples where !isOurs(s) {
                let product = s.sourceRevision.productType ?? ""
                let seeded = (s.metadata?[Self.seedKey] as? Bool) == true
                if !seeded, product.hasPrefix("iPhone") || product.hasPrefix("iPad") { continue }
                let key = s.sourceRevision.source.bundleIdentifier
                var entry = bySource[key] ?? (seeded ? "Self-test" : s.sourceRevision.source.name, product.hasPrefix("Watch"), 0)
                entry.kcal += s.quantity.doubleValue(for: .kilocalorie())
                bySource[key] = entry
            }
            let best = bySource.values.sorted { ($0.watch ? 1 : 0, $0.kcal) > ($1.watch ? 1 : 0, $1.kcal) }.first
            if let best, best.kcal > 1 { v.activeEnergy = best.kcal; v.energySourceName = best.name }
        }
        return v
    }

    private func snowPredicate() -> NSPredicate {
        NSCompoundPredicate(orPredicateWithSubpredicates: Self.snowActivities.map { HKQuery.predicateForWorkouts(with: $0) })
    }

    /// A snow workout from a watch or another app that covers most of this day, if there is one.
    @MainActor
    func foreignWorkout(overlapping rec: Recording) async -> ForeignWorkout? {
        guard available else { return nil }
        let window = HKQuery.predicateForSamples(withStart: rec.start, end: rec.end, options: [])
        let d = HKSampleQueryDescriptor(
            predicates: [.workout(NSCompoundPredicate(andPredicateWithSubpredicates: [window, snowPredicate()]))], sortDescriptors: [SortDescriptor(\.startDate)])
        guard let found = try? await d.result(for: store) else { return nil }
        for w in found where !isOurs(w) && w.uuid != rec.healthImportedFrom {
            let overlap = min(w.endDate, rec.end).timeIntervalSince(max(w.startDate, rec.start))
            let shorter = min(w.endDate.timeIntervalSince(w.startDate), rec.end.timeIntervalSince(rec.start))
            if shorter > 0, overlap / shorter >= 0.5 { return ForeignWorkout(id: w.uuid, sourceName: sourceName(w), start: w.startDate, end: w.endDate) }
        }
        return nil
    }

    private func sourceName(_ o: HKObject) -> String {
        (o.metadata?[Self.seedKey] as? Bool) == true ? "Apple Watch (self-test)" : o.sourceRevision.source.name
    }

    /// Every ski, snowboard and nordic workout in Health, newest first.
    @MainActor
    func snowWorkouts(since: Date? = nil) async -> [HKWorkout] {
        guard available else { return [] }
        var parts = [snowPredicate()]
        if let since { parts.append(HKQuery.predicateForSamples(withStart: since, end: nil, options: [])) }
        let d = HKSampleQueryDescriptor(predicates: [.workout(NSCompoundPredicate(andPredicateWithSubpredicates: parts))], sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)])
        return (try? await d.result(for: store)) ?? []
    }

    private func routeLocations(of workout: HKWorkout) async -> [CLLocation] {
        let d = HKSampleQueryDescriptor(predicates: [.workoutRoute(HKQuery.predicateForObjects(from: workout))], sortDescriptors: [SortDescriptor(\.startDate)])
        guard let routes = try? await d.result(for: store) else { return [] }
        var out: [CLLocation] = []
        for route in routes {
            do { for try await l in HKWorkoutRouteQueryDescriptor(route).results(for: store) { out.append(l) } } catch {}
        }
        return out
    }

    /// Reads a workout's route as track points. Returns nil when it has no usable route.
    @MainActor
    func load(_ workout: HKWorkout) async -> LoadedWorkout? {
        let locations = await routeLocations(of: workout).sorted { $0.timestamp < $1.timestamp }
        var points: [TrackPoint] = []
        points.reserveCapacity(locations.count)
        for l in locations {
            let t = l.timestamp.timeIntervalSinceReferenceDate
            if let last = points.last, t <= last.t { continue }
            points.append(TrackPoint(t: t, lat: l.coordinate.latitude, lon: l.coordinate.longitude, alt: l.altitude, speed: l.speed >= 0 ? l.speed : -1))
        }
        guard points.count > 10 else { return nil }
        let sport: Sport = switch workout.workoutActivityType {
        case .snowboarding: .snowboard
        case .crossCountrySkiing: .nordic
        default: .ski
        }
        let ours = isOurs(workout)
        let kcal = workout.statistics(for: Self.energy)?.sumQuantity()?.doubleValue(for: .kilocalorie())
        return LoadedWorkout(
            id: workout.uuid, ours: ours, externalID: (workout.metadata?[HKMetadataKeyExternalUUID] as? String).flatMap(UUID.init(uuidString:)),
            sourceName: sourceName(workout), sport: sport, start: workout.startDate, end: workout.endDate, points: points,
            // Our own figure is an estimate we can rebuild; only someone else's counts as measured.
            activeEnergy: ours ? nil : kcal,
            title: ours ? workout.metadata?[Self.titleKey] as? String : nil, notes: ours ? workout.metadata?[Self.notesKey] as? String : nil,
            conditions: ours ? (workout.metadata?[Self.conditionsKey] as? String).map { $0.split(separator: "|").map(String.init) } ?? [] : [])
    }

    /// Reads a workout back in full, to show what Health holds and to check a save.
    @MainActor
    func summary(of id: UUID) async -> HealthWorkoutSummary? {
        guard available else { return nil }
        let d = HKSampleQueryDescriptor(predicates: [.workout(HKQuery.predicateForObject(with: id))], sortDescriptors: [SortDescriptor(\.startDate)], limit: 1)
        guard let w = try? await d.result(for: store).first else { return nil }
        let distance = [Self.downhillDistance, Self.distanceType(for: .nordic)].compactMap { $0 }
            .compactMap { w.statistics(for: $0)?.sumQuantity()?.doubleValue(for: .meter()) }.reduce(0, +)
        let activity = switch w.workoutActivityType {
        case .downhillSkiing: "Downhill skiing"
        case .snowboarding: "Snowboarding"
        case .crossCountrySkiing: "Cross-country skiing"
        default: "Snow sports"
        }
        return HealthWorkoutSummary(
            id: w.uuid, sourceName: sourceName(w), activity: activity, start: w.startDate, end: w.endDate,
            runs: (w.workoutEvents ?? []).filter { $0.type == .segment }.count, distance: distance,
            energy: w.statistics(for: Self.energy)?.sumQuantity()?.doubleValue(for: .kilocalorie()) ?? 0, routePoints: await routeLocations(of: w).count,
            elevationDescended: (w.metadata?[HKMetadataKeyElevationDescended] as? HKQuantity)?.doubleValue(for: .meter()),
            externalID: w.metadata?[HKMetadataKeyExternalUUID] as? String)
    }

    // MARK: Writing

    /// Workouts this app wrote for a day, found by the stored id and by the day's own id in the workout's metadata.
    private func ownWorkouts(for rec: Recording) async -> [HKWorkout] {
        var preds = [HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID, allowedValues: [rec.id.uuidString])]
        if let id = rec.healthWorkoutID { preds.append(HKQuery.predicateForObject(with: id)) }
        let d = HKSampleQueryDescriptor(predicates: [.workout(NSCompoundPredicate(orPredicateWithSubpredicates: preds))], sortDescriptors: [SortDescriptor(\.startDate)])
        return ((try? await d.result(for: store)) ?? []).filter { $0.sourceRevision.source == HKSource.default() }
    }

    /// Deletes workouts together with the distance, energy and route samples saved with them.
    private func delete(_ workouts: [HKWorkout]) async throws {
        for w in workouts {
            let attached = HKQuery.predicateForObjects(from: w)
            var objects: [HKObject] = []
            for type in [Self.downhillDistance, Self.energy, Self.distanceType(for: .nordic)].compactMap({ $0 }) {
                let d = HKSampleQueryDescriptor(predicates: [.quantitySample(type: type, predicate: attached)], sortDescriptors: [SortDescriptor(\.startDate)])
                objects += ((try? await d.result(for: store)) ?? []).filter { $0.sourceRevision.source == HKSource.default() }
            }
            let routes = HKSampleQueryDescriptor(predicates: [.workoutRoute(attached)], sortDescriptors: [SortDescriptor(\.startDate)])
            objects += (try? await routes.result(for: store)) ?? []
            if !objects.isEmpty { try await store.delete(objects) }
            try await store.delete(w)
        }
    }

    /// Removes this app's workout for a day from Health. Returns how many workouts were removed.
    @MainActor @discardableResult
    func remove(_ rec: Recording) async -> Int {
        guard available else { return 0 }
        let mine = await ownWorkouts(for: rec)
        do {
            try await delete(mine)
            lastResult = mine.isEmpty ? "Nothing to remove from Health." : "Removed from Health."
            return mine.count
        } catch {
            lastResult = "Could not remove from Health: \(error.localizedDescription)"
            return 0
        }
    }

    static func activityType(for sport: Sport) -> HKWorkoutActivityType {
        switch sport {
        case .snowboard, .splitboard: .snowboarding
        case .nordic: .crossCountrySkiing
        case .ski, .telemark: .downhillSkiing
        }
    }

    private static func runMetadata(_ s: SegmentStats) -> [String: Any] {
        var m: [String: Any] = [HKMetadataKeyElevationDescended: HKQuantity(unit: .meter(), doubleValue: s.vertical)]
        let mps = HKUnit.meter().unitDivided(by: .second())
        if s.topSpeed > 0 { m[HKMetadataKeyMaximumSpeed] = HKQuantity(unit: mps, doubleValue: s.topSpeed) }
        if s.avgSpeed > 0 { m[HKMetadataKeyAverageSpeed] = HKQuantity(unit: mps, doubleValue: s.avgSpeed) }
        // Health wants grade as rise over run, where 100 % is a 45° slope.
        if s.avgPitch > 0 { m[HKMetadataKeyAlpineSlopeGrade] = HKQuantity(unit: .percent(), doubleValue: tan(s.avgPitch * .pi / 180)) }
        return m
    }

    /// Writes a day as one workout: a segment per run, distance per run, energy unless a device already measured it,
    /// and the whole route. Saving again replaces the earlier workout instead of adding a second.
    @MainActor
    func save(_ rec: Recording, points: [TrackPoint], force: Bool = false) async -> SaveResult {
        guard available else { lastResult = "Apple Health is not available on this device."; return .failed(lastResult!) }
        guard rec.healthImportedFrom == nil else { lastResult = "This day came from Apple Health and is already there."; return .notOurs }
        refreshAccess()
        guard access == .allowed else {
            lastResult = "Powderlog is not allowed to save workouts. Turn it on in the Health app under Sharing → Apps."
            return .notAllowed
        }
        if !force, rec.healthWorkoutID == nil, let other = await foreignWorkout(overlapping: rec) {
            lastResult = "\(other.sourceName) already saved a workout for this time."
            return .alreadyInHealth(other)
        }
        guard rec.end > rec.start else { lastResult = "This day is too short to save."; return .failed(lastResult!) }

        let config = HKWorkoutConfiguration()
        config.activityType = Self.activityType(for: rec.sport)
        config.locationType = .outdoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
        do {
            // Replace, never duplicate.
            try await delete(await ownWorkouts(for: rec))

            try await builder.beginCollection(at: rec.start)
            let distanceType = Self.distanceType(for: rec.sport)
            // Energy a watch measured is already in Health; writing it again would count it twice.
            let energyParts = rec.energySource == .health ? nil : Energy.split(total: rec.stats.calories, segments: rec.segments)
            var samples: [HKSample] = []
            var events: [HKWorkoutEvent] = []
            for (i, seg) in rec.segments.enumerated() {
                let s = max(rec.start, Date(timeIntervalSinceReferenceDate: seg.startTime)), e = min(rec.end, Date(timeIntervalSinceReferenceDate: seg.endTime))
                guard e > s else { continue }
                if seg.kind == .run {
                    let meta = Self.runMetadata(seg.stats)
                    if let distanceType, seg.stats.distance > 0 {
                        samples.append(HKQuantitySample(
                            type: distanceType, quantity: HKQuantity(unit: .meter(), doubleValue: seg.stats.distance), start: s, end: e,
                            metadata: rec.sport == .nordic ? nil : meta))
                    }
                    events.append(HKWorkoutEvent(type: .segment, dateInterval: DateInterval(start: s, end: e), metadata: meta))
                }
                if let kcal = energyParts?[i], kcal > 0.01 {
                    samples.append(HKQuantitySample(type: Self.energy, quantity: HKQuantity(unit: .kilocalorie(), doubleValue: kcal), start: s, end: e))
                }
            }
            if !samples.isEmpty { try await builder.addSamples(samples) }
            if !events.isEmpty { try await builder.addWorkoutEvents(events) }

            let mps = HKUnit.meter().unitDivided(by: .second())
            var meta: [String: Any] = [
                HKMetadataKeyExternalUUID: rec.id.uuidString,
                HKMetadataKeyIndoorWorkout: false,
                HKMetadataKeyElevationDescended: HKQuantity(unit: .meter(), doubleValue: rec.stats.vertical),
                HKMetadataKeyTimeZone: TimeZone.current.identifier,
            ]
            if rec.stats.topSpeed > 0 { meta[HKMetadataKeyMaximumSpeed] = HKQuantity(unit: mps, doubleValue: rec.stats.topSpeed) }
            if rec.stats.avgSpeed > 0 { meta[HKMetadataKeyAverageSpeed] = HKQuantity(unit: mps, doubleValue: rec.stats.avgSpeed) }
            // What the rider typed travels with the workout, so restoring from Health brings back more than the track.
            if let title = rec.title, !title.isEmpty { meta[Self.titleKey] = title }
            if !rec.notes.isEmpty { meta[Self.notesKey] = rec.notes }
            if !rec.conditions.isEmpty { meta[Self.conditionsKey] = rec.conditions.joined(separator: "|") }
            try await builder.addMetadata(meta)
            try await builder.endCollection(at: rec.end)
            guard let workout = try await builder.finishWorkout() else { lastResult = "Health did not save the workout."; return .failed(lastResult!) }

            if !points.isEmpty {
                let route = HKWorkoutRouteBuilder(healthStore: store, device: .local())
                // The track does not keep each fix's accuracy, so a typical phone figure is used for every point.
                let locations = points.map { p in
                    CLLocation(
                        coordinate: p.coord.cl, altitude: p.alt, horizontalAccuracy: 10, verticalAccuracy: 10, course: -1, courseAccuracy: -1,
                        speed: p.speed >= 0 ? p.speed : -1, speedAccuracy: -1, timestamp: p.date)
                }
                var i = 0
                while i < locations.count {
                    try await route.insertRouteData(Array(locations[i..<min(i + 500, locations.count)]))
                    i += 500
                }
                try await route.finishRoute(with: workout, metadata: nil)
            }
            lastResult = "Saved to Apple Health."
            return .saved(workout.uuid)
        } catch {
            builder.discardWorkout()
            lastResult = "Could not save to Health: \(error.localizedDescription)"
            return .failed(lastResult!)
        }
    }

    // MARK: Live heart rate

    /// Streams heart-rate readings as they reach the phone. A watch only sends them promptly while it is running a workout itself.
    func startLiveHeartRate(onSample: @escaping (HeartSample) -> Void) {
        stopLiveHeartRate()
        guard available else { return }
        let from = HKQuery.predicateForSamples(withStart: Date(), end: nil, options: .strictStartDate)
        let query = HKAnchoredObjectQueryDescriptor(predicates: [.quantitySample(type: Self.heartRate, predicate: from)], anchor: nil)
        liveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                for try await update in query.results(for: self.store) {
                    guard let s = update.addedSamples.max(by: { $0.endDate < $1.endDate }) else { continue }
                    let sample = HeartSample(t: s.endDate.timeIntervalSinceReferenceDate, bpm: s.quantity.doubleValue(for: Self.bpm))
                    self.liveHeartRate = sample
                    onSample(sample)
                }
            } catch {}
        }
    }

    func stopLiveHeartRate() {
        liveTask?.cancel()
        liveTask = nil
        liveHeartRate = nil
    }
}
