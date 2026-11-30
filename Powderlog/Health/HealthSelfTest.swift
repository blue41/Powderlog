#if DEBUG
    import CoreLocation
    import Foundation
    import HealthKit

    /// Exercises the Apple Health round trip against the real HealthKit store and writes what it read back to
    /// `Documents/Powderlog/health-selftest.json`. Launch with `-healthSelfTest run`, undo with `-healthSelfTest cleanup`.
    ///
    /// A simulator has no watch, so the test plays one: it writes heart rate, active energy and a snowboard workout
    /// tagged with `HealthService.seedKey`, which the rest of the app treats as coming from another device.
    struct HealthSelfTest {
        let model: AppModel

        struct Check: Codable {
            var name: String
            var pass: Bool
            var detail: String
        }

        private var store: HKHealthStore { model.health.store }
        private var seedTag: [String: Any] { [HealthService.seedKey: true] }
        static let titlePrefix = "Health self-test"
        /// Fixed ids, so test days are recognisable even after a round trip through Health.
        static let ids = (1...3).map { UUID(uuidString: "00000000-0000-4000-8000-00000000900\($0)")! }

        @MainActor
        func run(_ mode: String) async {
            var checks: [Check] = []
            func check(_ name: String, _ pass: Bool, _ detail: String = "") {
                checks.append(Check(name: name, pass: pass, detail: detail))
                print("health-selftest \(pass ? "PASS" : "FAIL") \(name) \(detail)")
            }
            defer {
                let url = Disk.root.appendingPathComponent("health-selftest.json")
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try? enc.encode(checks).write(to: url, options: .atomic)
            }

            let connected = await model.connectHealth()
            check("access", connected && model.health.access == .allowed, "\(model.health.access)")
            guard connected, model.health.access == .allowed else { return }

            await cleanup()
            let leftovers = await seededCount()
            check("cleanup leaves no test data", leftovers == 0 && !model.log.recordings.contains { isTestDay($0) }, "\(leftovers) seeded objects")
            if mode == "cleanup" { return }

            model.settings.readHealthVitals = true
            model.settings.useHealthProfile = true
            let daysBefore = model.log.recordings.count

            // Profile
            try? await store.save(HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: 82), start: Date(), end: Date(), metadata: seedTag))
            await model.refreshHealthProfile()
            check("weight read from Health", model.settings.profile.weightKg == 82, "\(model.settings.profile.weightKg) kg")

            // Day A: the phone recorded it while a watch measured heart rate and energy.
            let a = makeDay(daysAgo: 40, seed: 9001, title: "\(Self.titlePrefix) A")
            model.log.add(a.rec, points: a.points)
            await seedVitals(from: a.rec.start, to: a.rec.end, kcal: 640)
            let note = await model.pullVitals(a.rec.id)
            if let rec = model.day(a.rec.id) {
                let pts = model.log.points(for: rec.id)
                check("heart rate merged from Health", rec.heartSource == "health" && HeartRate.coverage(pts) > 0.95, "coverage \(HeartRate.coverage(pts)), avg \(rec.stats.avgHR ?? 0), note \(note ?? "nil")")
                check("heart rate values plausible", (75...145).contains(rec.stats.avgHR ?? 0) && (rec.stats.maxHR ?? 0) <= 146, "avg \(rec.stats.avgHR ?? 0) max \(rec.stats.maxHR ?? 0)")
                check("measured energy replaces the estimate", rec.energySource == .health && abs(rec.stats.calories - 640) < 1, "\(rec.stats.calories) kcal, source \(String(describing: rec.energySource))")
                check("zones stored", rec.zoneSeconds?.count == 5 && abs((rec.zoneSeconds ?? []).reduce(0, +) - rec.stats.totalTime) < 120)
            }
            let savedA = await model.saveToHealth(a.rec.id, ask: false)
            if case .saved(let wid) = savedA, let rec = model.day(a.rec.id), let s = await model.health.summary(of: wid) {
                check("A saved and linked", rec.healthWorkoutID == wid && s.externalID == rec.id.uuidString)
                check("A one segment per run", s.runs == rec.stats.runs && s.runs > 0, "\(s.runs) events vs \(rec.stats.runs) runs")
                check("A distance per run adds up", abs(s.distance - rec.stats.distance) < 1, "\(s.distance) vs \(rec.stats.distance)")
                check("A measured energy not written back", s.energy == 0, "\(s.energy) kcal in workout")
                check("A full route", s.routePoints == rec.pointCount, "\(s.routePoints) of \(rec.pointCount)")
                check("A descent metadata", abs((s.elevationDescended ?? -1) - rec.stats.vertical) < 0.5, "\(s.elevationDescended ?? -1) vs \(rec.stats.vertical)")
            } else { check("A saved and linked", false, "\(savedA) \(model.health.lastResult ?? "")") }
            _ = await model.saveToHealth(a.rec.id, ask: false, force: true)
            let aCopies = await workoutCount(external: a.rec.id)
            check("saving twice leaves one workout", aCopies == 1, "\(aCopies)")

            // Day B: phone only, nothing from a watch.
            let b = makeDay(daysAgo: 41, seed: 9002, title: "\(Self.titlePrefix) B")
            model.log.add(b.rec, points: b.points)
            await model.pullVitals(b.rec.id)
            let savedB = await model.saveToHealth(b.rec.id, ask: false)
            if case .saved(let wid) = savedB, let rec = model.day(b.rec.id), let s = await model.health.summary(of: wid) {
                check("B estimate source", rec.energySource == .estimate && rec.heartSource == nil)
                check("B estimated energy written, split by segment", abs(s.energy - rec.stats.calories) < 0.5, "\(s.energy) vs \(rec.stats.calories)")
                check("B runs, distance, route", s.runs == rec.stats.runs && abs(s.distance - rec.stats.distance) < 1 && s.routePoints == rec.pointCount, "\(s.runs) runs, \(s.routePoints) points")
                check("B activity", s.activity == "Downhill skiing", s.activity)
            } else { check("B saved", false, "\(savedB) \(model.health.lastResult ?? "")") }
            if var rec = model.day(b.rec.id) {
                rec.sport = .snowboard
                model.log.update(rec)
                _ = await model.saveToHealth(rec.id, ask: false, force: true)
                let s = await model.day(rec.id)?.healthWorkoutID.asyncFlatMap { await model.health.summary(of: $0) }
                let copies = await workoutCount(external: rec.id)
                check("B sport change follows to Health", s?.activity == "Snowboarding" && copies == 1, "\(s?.activity ?? "nil"), \(copies) workout")
            }

            // C: a workout only a watch recorded.
            let c = makeDay(daysAgo: 42, seed: 9003, title: "\(Self.titlePrefix) C")
            let foreignID = await seedForeignWorkout(c.points, kcal: 480)
            check("foreign workout seeded", foreignID != nil)
            model.log.add(c.rec, points: c.points)
            let blocked = await model.saveToHealth(c.rec.id, ask: false)
            if case .alreadyInHealth(let f) = blocked { check("no second workout when a watch recorded the day", f.id == foreignID, f.sourceName) } else {
                check("no second workout when a watch recorded the day", false, "\(blocked)")
            }
            let cCopies = await workoutCount(external: c.rec.id)
            check("nothing written for the blocked day", cCopies == 0, "\(cCopies)")
            model.log.delete(c.rec.id)

            let text = await model.importFromHealth(all: true, ask: false)
            let imported = model.log.recordings.first { $0.healthImportedFrom == foreignID }
            check("foreign workout imported as a day", imported != nil && imported?.source == "health", text)
            if let imported {
                check("imported day has runs from its route", imported.stats.runs > 0 && imported.pointCount == c.points.count, "\(imported.stats.runs) runs, \(imported.pointCount) points")
                check("imported sport and energy", imported.sport == .snowboard && abs((imported.healthEnergy ?? 0) - 480) < 1 && imported.energySource == .health, "\(imported.sport) \(imported.healthEnergy ?? 0)")
                let again = await model.saveToHealth(imported.id, ask: false)
                check("imported day is never written back", again == .notOurs, "\(again)")
            }
            let countAfterImport = model.log.recordings.count
            let second = await model.importFromHealth(all: true, ask: false)
            check("importing twice adds nothing", model.log.recordings.count == countAfterImport, second)

            // Removing.
            await model.removeFromHealth(b.rec.id)
            let bStart = b.rec.start, bEnd = b.rec.end
            let bWorkouts = await workoutCount(external: b.rec.id), bSamples = await ownSampleCount(from: bStart, to: bEnd)
            check("B removed with its samples and route", bWorkouts == 0 && bSamples == 0 && model.day(b.rec.id)?.healthWorkoutID == nil, "workouts \(bWorkouts), samples and routes \(bSamples)")
            _ = await model.saveToHealth(b.rec.id, ask: false)
            if let rec = model.day(b.rec.id) { model.deleteDays([rec]) }
            var gone = false
            for _ in 0..<20 where !gone {
                try? await Task.sleep(for: .milliseconds(300))
                gone = await workoutCount(external: b.rec.id) == 0
            }
            check("deleting a day removes its workout", gone && model.day(b.rec.id) == nil)

            // Health as a backup: lose the day locally, get it back from its workout.
            let before = model.day(a.rec.id)
            model.log.delete(a.rec.id)
            let restoreText = await model.importFromHealth(all: true, ask: false)
            let restored = model.day(a.rec.id)
            check("day restored from its own workout", restored != nil && restored?.healthWorkoutID == before?.healthWorkoutID && restored?.pointCount == before?.pointCount && restored?.source == "recorded", restoreText)
            check("title, notes and conditions come back", restored?.title == before?.title && restored?.notes == before?.notes && restored?.conditions == before?.conditions, restored?.title ?? "nil")
            check("restored day matches", restored?.stats.runs == before?.stats.runs && abs((restored?.stats.vertical ?? 0) - (before?.stats.vertical ?? -1)) < 1 && restored?.heartSource == "health" && restored?.energySource == .health,
                  "runs \(restored?.stats.runs ?? -1) vs \(before?.stats.runs ?? -1), energy \(restored?.stats.calories ?? 0)")

            // Deleting an imported day must stick.
            if let imported = model.log.recordings.first(where: { $0.healthImportedFrom == foreignID }) {
                model.deleteDays([imported])
                let after = await model.importFromHealth(all: true, ask: false)
                check("a deleted imported day does not come back", !model.log.recordings.contains { $0.healthImportedFrom == foreignID }, after)
            }

            check("logbook otherwise untouched", model.log.recordings.count == daysBefore + 1, "\(daysBefore) before, \(model.log.recordings.count) now")
        }

        private func isTestDay(_ r: Recording) -> Bool {
            (r.title ?? "").hasPrefix(Self.titlePrefix) || r.healthSourceName == "Apple Watch (self-test)" || Self.ids.contains(r.id)
        }

        private func makeDay(daysAgo: Int, seed: UInt64, title: String) -> (rec: Recording, points: [TrackPoint]) {
            let map = model.resorts.bundledDemoMap()
            let start = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Calendar.current.startOfDay(for: Date()))!.addingTimeInterval(9 * 3600)
            var sim = SkiDaySimulator(map: map, seed: seed, options: .init(interval: 2, length: 2 * 3600, skill: 0.6, lunch: false, heartRate: false))
            let pts = sim.generate(start: start)
            var rec = Segmenter().recording(
                from: pts, sport: .ski, resortID: model.resorts.demoResort.id, resortName: model.resorts.demoResort.name, map: map, source: "recorded",
                id: Self.ids[Int(seed) - 9001])
            rec.title = title
            rec.notes = "Written by the Health self-test."
            rec.conditions = ["Powder", "Bluebird"]
            model.restat(&rec, points: pts)
            return (rec, pts)
        }

        /// Heart rate every five seconds and energy every minute, as a watch running a workout would leave behind.
        private func seedVitals(from start: Date, to end: Date, kcal: Double) async {
            var samples: [HKSample] = []
            var t = start
            while t <= end {
                let bpm = 110 + 35 * sin(t.timeIntervalSince(start) / 300)
                samples.append(HKQuantitySample(type: HealthService.heartRate, quantity: HKQuantity(unit: HealthService.bpm, doubleValue: bpm.rounded()), start: t, end: t, metadata: seedTag))
                t += 5
            }
            let minutes = max(1, Int(end.timeIntervalSince(start) / 60))
            for m in 0..<minutes {
                let s = start.addingTimeInterval(Double(m) * 60)
                samples.append(HKQuantitySample(type: HealthService.energy, quantity: HKQuantity(unit: .kilocalorie(), doubleValue: kcal / Double(minutes)), start: s, end: s.addingTimeInterval(60), metadata: seedTag))
            }
            try? await store.save(samples)
        }

        private func seedForeignWorkout(_ points: [TrackPoint], kcal: Double) async -> UUID? {
            guard let first = points.first, let last = points.last else { return nil }
            let config = HKWorkoutConfiguration()
            config.activityType = .snowboarding
            config.locationType = .outdoor
            let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
            do {
                try await builder.beginCollection(at: first.date)
                try await builder.addSamples([HKQuantitySample(type: HealthService.energy, quantity: HKQuantity(unit: .kilocalorie(), doubleValue: kcal), start: first.date, end: last.date, metadata: seedTag)])
                try await builder.addMetadata(seedTag)
                try await builder.endCollection(at: last.date)
                guard let workout = try await builder.finishWorkout() else { return nil }
                let route = HKWorkoutRouteBuilder(healthStore: store, device: .local())
                let locations = points.map { CLLocation(coordinate: $0.coord.cl, altitude: $0.alt, horizontalAccuracy: 5, verticalAccuracy: 5, course: -1, speed: max(0, $0.speed), timestamp: $0.date) }
                var i = 0
                while i < locations.count { try await route.insertRouteData(Array(locations[i..<min(i + 500, locations.count)])); i += 500 }
                try await route.finishRoute(with: workout, metadata: seedTag)
                return workout.uuid
            } catch {
                print("health-selftest seed workout failed: \(error)")
                return nil
            }
        }

        private func workoutCount(external id: UUID) async -> Int {
            let p = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID, allowedValues: [id.uuidString])
            return ((try? await HKSampleQueryDescriptor(predicates: [.workout(p)], sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store)) ?? []).count
        }

        /// Distance, energy and route samples this app wrote in a window, not counting seeded ones.
        private func ownSampleCount(from start: Date, to end: Date) async -> Int {
            let window = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
            var n = 0
            for type in [HealthService.downhillDistance, HealthService.energy] {
                let d = HKSampleQueryDescriptor(predicates: [.quantitySample(type: type, predicate: window)], sortDescriptors: [SortDescriptor(\.startDate)])
                n += ((try? await d.result(for: store)) ?? []).filter { model.health.isOurs($0) }.count
            }
            let routes = HKSampleQueryDescriptor(predicates: [.workoutRoute(window)], sortDescriptors: [SortDescriptor(\.startDate)])
            n += ((try? await routes.result(for: store)) ?? []).filter { model.health.isOurs($0) }.count
            return n
        }

        private func seededCount() async -> Int {
            let tagged = HKQuery.predicateForObjects(withMetadataKey: HealthService.seedKey)
            var n = 0
            for type in [HealthService.heartRate, HealthService.energy, HKQuantityType(.bodyMass)] {
                n += ((try? await HKSampleQueryDescriptor(predicates: [.quantitySample(type: type, predicate: tagged)], sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store)) ?? []).count
            }
            n += ((try? await HKSampleQueryDescriptor(predicates: [.workout(tagged)], sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store)) ?? []).count
            return n
        }

        /// Removes everything the self-test put in Health and in the logbook.
        @MainActor
        func cleanup() async {
            for rec in model.log.recordings where isTestDay(rec) {
                await model.health.remove(rec)
                model.log.delete(rec.id)
            }
            let tagged = HKQuery.predicateForObjects(withMetadataKey: HealthService.seedKey)
            if let workouts = try? await HKSampleQueryDescriptor(predicates: [.workout(tagged)], sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store) {
                for w in workouts {
                    model.settings.dismissedHealthWorkouts.remove(w.uuid.uuidString)
                    let routes = (try? await HKSampleQueryDescriptor(predicates: [.workoutRoute(HKQuery.predicateForObjects(from: w))], sortDescriptors: [SortDescriptor(\.startDate)]).result(for: store)) ?? []
                    if !routes.isEmpty { try? await store.delete(routes) }
                    try? await store.delete(w)
                }
            }
            for type in [HealthService.heartRate, HealthService.energy, HKQuantityType(.bodyMass)] { await Self.deleteSeeded(type, from: store) }
            model.settings.healthProfile = nil
            await model.refreshHealthProfile()
        }

        /// Deletes the seeded samples of one type. Not tied to the main actor, so the predicate, which is not
        /// Sendable, is made and used in one place instead of being passed out of an isolated context.
        nonisolated private static func deleteSeeded(_ type: HKQuantityType, from store: HKHealthStore) async {
            _ = try? await store.deleteObjects(of: type, predicate: HKQuery.predicateForObjects(withMetadataKey: HealthService.seedKey))
        }
    }

    private extension Optional {
        func asyncFlatMap<T>(_ transform: (Wrapped) async -> T?) async -> T? {
            guard let self else { return nil }
            return await transform(self)
        }
    }
#endif
