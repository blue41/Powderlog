import SwiftUI

/// Everything about the Apple Health connection in one place: what is shared, what is read, and the bulk jobs.
struct HealthView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var working = false

    var body: some View {
        @Bindable var settings = model.settings
        let health = model.health
        let days = model.log.recordings
        let eligible = days.filter { $0.healthImportedFrom == nil && $0.source != "demo" && $0.source != "sample" }
        let inHealth = days.filter { $0.healthWorkoutID != nil }.count
        let fromHealth = days.filter { $0.healthImportedFrom != nil }.count

        Form {
            Section {
                status(health.access)
                if health.access != .unavailable {
                    Button(settings.healthConnected ? "Review what Powderlog can use" : "Connect Apple Health") {
                        Task { working = true; await model.connectHealth(); working = false }
                    }
                    .disabled(working)
                    .accessibilityIdentifier("connectHealth")
                }
            } footer: {
                Text("Apple Health tells an app whether it may save, but never whether it may read. If heart rate or weight stay empty below, check Health → Sharing → Apps → Powderlog.")
            }

            if health.access != .unavailable {
                Section {
                    Toggle("Save every day automatically", isOn: $settings.saveToHealth)
                    Toggle("Heart rate and energy from Health", isOn: $settings.readHealthVitals)
                    Toggle("Weight, age and sex from Health", isOn: $settings.useHealthProfile)
                    Toggle("Import workouts from a watch or other apps", isOn: $settings.importHealthWorkouts)
                } header: { Text("Keep in step") } footer: {
                    Text("A watch hands its heart rate and energy to the phone some time after the day ends, so Powderlog asks again each time you open a day for the next two days.")
                }
                .onChange(of: settings.saveToHealth) { _, on in if on, !settings.healthConnected { Task { await model.connectHealth() } } }
                .onChange(of: settings.useHealthProfile) { _, _ in Task { await model.refreshHealthProfile(); model.rezoneAll() } }
                .onChange(of: settings.importHealthWorkouts) { _, on in if on { Task { await model.healthForeground() } } }

                Section {
                    let p = settings.profile
                    let h = settings.useHealthProfile ? settings.healthProfile : nil
                    row("Weight", settings.units == .metric ? String(format: "%.0f kg", p.weightKg) : String(format: "%.0f lb", p.weightKg * 2.20462), fromHealth: h?.weightKg != nil)
                    row("Age", p.age.map { "\($0)" } ?? "Not known", fromHealth: h?.age != nil)
                    row("Sex", p.sex.map { $0.rawValue.capitalized } ?? "Not known", fromHealth: h?.sex != nil)
                    row("Resting heart rate", p.restingHR.map { String(format: "%.0f bpm", $0) } ?? "Not known", fromHealth: h?.restingHR != nil)
                    Stepper(value: $settings.maxHROverride, in: 0...230, step: 1) {
                        LabeledContent("Max heart rate") {
                            Text(settings.maxHROverride > 0 ? "\(settings.maxHROverride)" : String(format: "%.0f est.", p.maxHR))
                        }
                    }
                    .onChange(of: settings.maxHROverride) { old, new in
                        // Stepping up from "estimated" should start from the estimate, not from 1.
                        if old == 0, new == 1 { settings.maxHROverride = Int(BodyProfile(age: p.age).maxHR) }
                        else if new > 0, new < 120 { settings.maxHROverride = 0 }
                        model.rezoneAll()
                    }
                } header: { Text("You") } footer: {
                    Text("Used to work out energy from heart rate and to set your five heart-rate zones. Without a measured maximum it is estimated as 208 − 0.7 × age.")
                }

                Section {
                    LabeledContent("Days saved to Health", value: "\(inHealth) of \(eligible.count)")
                    if fromHealth > 0 { LabeledContent("Days that came from Health", value: "\(fromHealth)") }
                    if let p = model.healthProgress {
                        ProgressView(value: Double(p.done), total: Double(max(1, p.total))) { Text("Working… \(p.done) of \(p.total)").font(.footnote) }
                    }
                    Button("Save all days to Apple Health") { Task { await model.saveAllToHealth() } }
                        .disabled(model.healthProgress != nil || inHealth >= eligible.count)
                        .accessibilityIdentifier("saveAllHealth")
                    Button("Import ski and snowboard workouts") {
                        Task { model.healthMessage = await model.importFromHealth(all: true) }
                    }
                    .disabled(model.healthProgress != nil)
                    .accessibilityIdentifier("importHealth")
                    if let m = model.healthMessage { Text(m).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("Catch up") } footer: {
                    Text("Importing brings in workouts that have a route. Workouts Powderlog saved itself come back as the days they were, so Apple Health also works as a backup of your logbook.")
                }

                Section("What Powderlog saves") {
                    item("figure.skiing.downhill", "A workout for each day", "Downhill skiing, snowboarding or cross-country skiing, with total descent, top and average speed.")
                    item("flag.checkered", "Every run as a segment", "With its own descent, speeds and slope grade, plus downhill distance run by run.")
                    item("map", "The full route", "Every recorded point, so the day shows on a map in Fitness.")
                    item("flame", "Active energy", "Only when no watch measured it. Energy a watch already recorded is never written a second time.")
                    item("text.quote", "Your title, notes and conditions", "Stored with the workout so a restore brings them back. Other apps you allow to read workouts can see them.")
                }
                Section("What Powderlog reads") {
                    item("heart.fill", "Heart rate", "Shown on the day's chart, per-zone time and season summary. Never written back.")
                    item("bolt.heart", "Active energy", "A watch's measurement replaces the estimate.")
                    item("person.crop.circle", "Weight, date of birth, sex, resting heart rate", "For energy and zones.")
                    item("arrow.down.doc", "Ski and snowboard workouts with routes", "To import days recorded elsewhere, and to avoid saving a day a watch already saved.")
                }

                Section {
                    Button("Open the Health app") { if let url = URL(string: "x-apple-health://") { openURL(url) } }
                }
            }
        }
        .navigationTitle("Apple Health").navigationBarTitleDisplayMode(.inline)
        .task {
            model.health.refreshAccess()
            await model.refreshHealthProfile()
        }
    }

    @ViewBuilder
    private func status(_ access: HealthService.Access) -> some View {
        switch access {
        case .unavailable: Label("Apple Health is not available on this device.", systemImage: "heart.slash").foregroundStyle(.secondary)
        case .notAsked: Label("Not connected", systemImage: "heart").foregroundStyle(.secondary)
        case .denied:
            Label("Saving workouts is turned off. Turn it on in Health → Sharing → Apps → Powderlog.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .allowed: Label("Connected. Powderlog can save workouts.", systemImage: "heart.fill").foregroundStyle(.pink)
        }
    }

    private func row(_ label: String, _ value: String, fromHealth: Bool) -> some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                Text(value)
                if fromHealth { Image(systemName: "heart.fill").font(.caption2).foregroundStyle(.pink).accessibilityLabel("from Apple Health") }
            }
        }
    }

    private func item(_ icon: String, _ title: String, _ detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: icon).foregroundStyle(.pink) }
    }
}

/// Five bars showing time in each heart-rate zone, with the beats-per-minute range of each.
struct HeartZonesView: View {
    var seconds: [Double]
    var maxHR: Double

    static let colors: [Color] = [.gray, .blue, .green, .orange, .red]

    var body: some View {
        let total = max(1, seconds.reduce(0, +))
        let floors = HeartRate.zoneFloors(maxHR: maxHR)
        VStack(spacing: 6) {
            ForEach(0..<5, id: \.self) { z in
                HStack(spacing: 8) {
                    Text("Z\(z + 1)").font(.caption.weight(.bold)).frame(width: 22, alignment: .leading)
                    Text(z == 0 ? "< \(Int(floors[1]))" : z == 4 ? "\(Int(floors[4]))+" : "\(Int(floors[z]))–\(Int(floors[z + 1]) - 1)")
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary).frame(width: 58, alignment: .leading)
                    GeometryReader { g in
                        let share = (z < seconds.count ? seconds[z] : 0) / total
                        Capsule().fill(Self.colors[z]).frame(width: share > 0 ? max(3, g.size.width * share) : 0)
                    }
                    .frame(height: 8)
                    Text(Units.duration(z < seconds.count ? seconds[z] : 0)).font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 62, alignment: .trailing)
                }
            }
        }
    }
}

/// The Apple Health state of one day, with the actions that apply to it.
struct DayHealthCard: View {
    @Environment(AppModel.self) private var model
    var rec: Recording

    @State private var summary: HealthWorkoutSummary?
    @State private var foreign: ForeignWorkout?
    @State private var note: String?
    @State private var working = false

    var body: some View {
        let u = model.units
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Apple Health", systemImage: "heart.fill").font(.headline).foregroundStyle(.pink)
                    Spacer()
                    if working { ProgressView() }
                }

                if !model.health.available {
                    Text("Apple Health is not available on this device.").font(.footnote).foregroundStyle(.secondary)
                } else if rec.healthImportedFrom != nil {
                    line("arrow.down.circle.fill", "Recorded by \(rec.healthSourceName ?? "another app") and imported from Apple Health. Powderlog does not write it back.")
                } else if rec.healthWorkoutID != nil {
                    line("checkmark.circle.fill", "In Apple Health\(rec.healthSavedAt.map { " · saved \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")", tint: .green)
                    if let s = summary {
                        Text("Health holds: \(s.activity.lowercased()), \(s.runs) run\(s.runs == 1 ? "" : "s"), \(u.distanceText(s.distance)), \(s.energy > 0 ? "\(Units.grouped(s.energy)) kcal" : "no energy from Powderlog"), \(Units.grouped(Double(s.routePoints))) route points")
                            .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("healthSummary")
                    }
                } else {
                    line("circle", "Not in Apple Health yet")
                }

                if let f = foreign, rec.healthImportedFrom == nil {
                    line("applewatch", "\(f.sourceName) also recorded a workout for this time\(rec.healthWorkoutID == nil ? ", so Powderlog has not saved a second one." : ". You may want to remove Powderlog's copy.")", tint: .orange)
                }

                if let source = rec.heartSource {
                    line("waveform.path.ecg", "Heart rate \(source == "health" ? "from Apple Health" : source == "watch" ? "from your Apple Watch, live" : source == "file" ? "from the imported file" : "simulated for this sample day")")
                }
                line("flame", energyText)

                if model.health.available, rec.healthImportedFrom == nil {
                    HStack(spacing: 8) {
                        Button(rec.healthWorkoutID == nil ? (foreign == nil ? "Save to Apple Health" : "Save anyway") : "Update") { save() }
                            .buttonStyle(.borderedProminent).tint(.pink).accessibilityIdentifier("saveHealth")
                        if rec.healthWorkoutID != nil {
                            Button("Remove", role: .destructive) { run { await model.removeFromHealth(rec.id); note = model.health.lastResult } }
                                .buttonStyle(.bordered).accessibilityIdentifier("removeHealth")
                        }
                        Spacer()
                        Button { run { note = await model.pullVitals(rec.id, force: true) ?? "Nothing new in Apple Health for this day." } } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered).accessibilityLabel("Check Apple Health for heart rate and energy").accessibilityIdentifier("refreshHealth")
                    }
                    .font(.subheadline.weight(.semibold))
                    .disabled(working)
                }
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("healthNote") }
            }
        }
        .task(id: rec.healthWorkoutID) { await refresh() }
    }

    private var energyText: String {
        switch rec.energySource {
        case .health:
            // An imported workout's figure is whatever the app that recorded it wrote, which may itself be an estimate.
            rec.healthImportedFrom != nil ? "Energy as recorded by \(rec.healthSourceName ?? "the app that saved it"), read from Apple Health" : "Energy measured by a device and read from Apple Health"
        case .heartRate: "Energy worked out from heart rate, weight and age"
        default: "Energy estimated from time on runs and lifts"
        }
    }

    private func line(_ icon: String, _ text: String, tint: Color = .secondary) -> some View {
        Label { Text(text).font(.footnote) } icon: { Image(systemName: icon).foregroundStyle(tint) }
    }

    private func run(_ work: @escaping () async -> Void) {
        Task { working = true; await work(); await refresh(); working = false }
    }

    private func save() {
        run {
            switch await model.saveToHealth(rec.id, force: foreign != nil || rec.healthWorkoutID != nil) {
            case .saved: note = rec.healthWorkoutID == nil ? "Saved to Apple Health." : "Updated in Apple Health."
            default: note = model.health.lastResult
            }
        }
    }

    private func refresh() async {
        guard model.settings.healthConnected, model.health.available, let now = model.day(rec.id) else { summary = nil; return }
        summary = if let id = now.healthWorkoutID { await model.health.summary(of: id) } else { nil }
        foreign = now.healthImportedFrom == nil ? await model.health.foreignWorkout(overlapping: now) : nil
    }
}
