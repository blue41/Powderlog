import Charts
import MapKit
import SwiftUI

struct DayDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var recordingID: UUID

    @State private var points: [TrackPoint] = []
    @State private var coloring: TrackColoring = .speed
    @State private var lines: [ColoredLine] = []
    @State private var samples: [ChartSample] = []
    @State private var editing = false
    @State private var confirmDelete = false
    @State private var replay: ReplayRequest?
    @State private var shareURL: URL?
    @State private var gpxURL: URL?
    @State private var showAllSegments = false

    private var rec: Recording? { model.log.recordings.first { $0.id == recordingID } }
    private var u: Units { model.units }

    var body: some View {
        Group {
            if let rec { content(rec) } else { ContentUnavailableView("Day not found", systemImage: "questionmark.folder") }
        }
        .background(Theme.page)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: recordingID) {
            load()
            // A watch's heart rate and energy often arrive after the day was saved, so look again on opening.
            if await model.pullVitals(recordingID) != nil { load() }
            await model.ensureNamed(recordingID)
        }
    }

    private func load() {
        guard let rec else { return }
        points = model.log.points(for: rec.id)
        lines = TrackLines.build(points: points, segments: rec.segments, coloring: coloring)
        samples = ChartData.samples(points: points, segments: rec.segments)
    }

    @ViewBuilder
    private func content(_ rec: Recording) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(rec)
                mapCard(rec)
                statGrid(rec)
                timeSplit(rec)
                charts(rec)
                timeline(rec)
                DayHealthCard(rec: rec)
                actions(rec)
                if !rec.notes.isEmpty {
                    Card { VStack(alignment: .leading, spacing: 4) { Text("Notes").font(.caption.weight(.semibold)).foregroundStyle(.secondary); Text(rec.notes) } }
                }
            }
            .padding(16)
        }
        .navigationTitle(rec.start.dayLabel)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { editing = true } label: { Label("Edit details", systemImage: "pencil") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete day", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $editing) { EditDayView(recording: rec) }
        .fullScreenCover(item: $replay) { ReplayView(request: $0) }
        .confirmationDialog(
            rec.healthWorkoutID == nil ? "Delete this day? This cannot be undone." : "Delete this day? Its workout is removed from Apple Health too. This cannot be undone.",
            isPresented: $confirmDelete, titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { model.deleteDays([rec]); dismiss() }
        }
        .onChange(of: coloring) { _, c in lines = TrackLines.build(points: points, segments: rec.segments, coloring: c) }
        .onChange(of: rec.segments) { _, _ in load() }
        .onChange(of: rec.stats) { _, _ in load() }
    }

    private func header(_ rec: Recording) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(rec.displayName).font(.largeTitle.weight(.bold)).lineLimit(2).minimumScaleFactor(0.7)
            Text("\(rec.start.longDayLabel) · \(rec.start.timeLabel)–\(rec.end.timeLabel)").font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                chip(rec.sport.label, "figure.skiing.downhill")
                ForEach(rec.conditions, id: \.self) { chip($0, "snowflake") }
                if rec.source != "recorded" { chip(rec.segmentSource == "slopes" ? "From Slopes" : rec.source == "health" ? "From Health" : rec.source.capitalized, "info.circle") }
            }
        }
    }

    private func chip(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon).font(.caption.weight(.medium)).padding(.horizontal, 9).padding(.vertical, 5)
            .background(Color(.tertiarySystemFill), in: Capsule())
    }

    private func mapCard(_ rec: Recording) -> some View {
        VStack(spacing: 0) {
            Map(initialPosition: TrackLines.region(for: rec.bounds).map { .region($0) } ?? .automatic, interactionModes: [.pan, .zoom]) {
                ForEach(lines) { l in
                    MapPolyline(coordinates: l.coords).stroke(l.color, style: StrokeStyle(lineWidth: l.width, lineCap: .round, lineJoin: .round))
                }
            }
            .mapStyle(.standard(elevation: .realistic, emphasis: .muted))
            .frame(height: 280)
            HStack(spacing: 10) {
                Picker("Colour by", selection: $coloring) { ForEach(TrackColoring.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.menu).labelsHidden()
                Spacer()
                Button {
                    replay = ReplayRequest(title: rec.displayName, tracks: [.init(label: "You", color: Theme.accent, points: points)], segments: rec.segments, threeD: false)
                } label: { Label("Replay", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("replayDay")
                Button {
                    model.gate(.replay3D) {
                        replay = ReplayRequest(title: rec.displayName, tracks: [.init(label: "You", color: Theme.accent, points: points)], segments: rec.segments, threeD: true)
                    }
                } label: { Label("3D", systemImage: "rotate.3d") }
                    .buttonStyle(.bordered)
            }
            .padding(10)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func statGrid(_ rec: Recording) -> some View {
        let s = rec.stats
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            StatTile(label: "Vertical", value: u.height(s.vertical), unit: u.heightUnit, icon: "arrow.down.right", tint: Theme.accent)
            StatTile(label: "Runs", value: "\(s.runs)", icon: "figure.skiing.downhill")
            StatTile(label: "Top speed", value: u.speed(s.topSpeed), unit: u.speedUnit, icon: "gauge.with.dots.needle.67percent")
            StatTile(label: "Distance", value: u.distance(s.distance), unit: u.distanceUnit)
            StatTile(label: "Avg speed", value: u.speed(s.avgSpeed), unit: u.speedUnit)
            StatTile(label: "Lifts", value: "\(s.lifts)", icon: "cablecar")
            StatTile(label: "Peak alt", value: u.height(s.maxAlt), unit: u.heightUnit, icon: "mountain.2")
            StatTile(label: "Tallest run", value: u.height(s.tallestRun), unit: u.heightUnit)
            StatTile(label: "Longest run", value: u.distance(s.longestRun), unit: u.distanceUnit)
            StatTile(label: "Steepest", value: String(format: "%.0f°", s.maxPitch))
            StatTile(label: rec.energySource == .health && rec.healthImportedFrom == nil ? "Active energy" : rec.energySource == .health ? "Energy" : "Energy (est.)", value: Units.grouped(s.calories), unit: "kcal", icon: "flame")
            if let hr = s.avgHR { StatTile(label: "Avg heart", value: String(format: "%.0f", hr), unit: "bpm", icon: "heart.fill", tint: .pink) }
        }
    }

    private func timeSplit(_ rec: Recording) -> some View {
        let s = rec.stats
        let total = max(1, s.runTime + s.liftTime + s.idleTime)
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Where the time went").font(.headline)
                GeometryReader { g in
                    HStack(spacing: 2) {
                        Theme.run.frame(width: max(2, g.size.width * s.runTime / total))
                        Theme.lift.frame(width: max(2, g.size.width * s.liftTime / total))
                        Color.gray.opacity(0.3)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 12)
                HStack {
                    legend("On runs", Units.duration(s.runTime), Theme.run)
                    Spacer()
                    legend("On lifts", Units.duration(s.liftTime), Theme.lift)
                    Spacer()
                    legend("Resting", Units.duration(s.idleTime), Color.gray.opacity(0.5))
                }
            }
        }
    }

    private func legend(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
                Text(label).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func charts(_ rec: Recording) -> some View {
        if samples.count > 2 {
            let minAlt = u.heightValue(samples.map(\.alt).min() ?? 0), maxAlt = u.heightValue(samples.map(\.alt).max() ?? 1)
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Altitude").font(.headline)
                    Chart(samples) { s in
                        AreaMark(x: .value("Minutes", s.minutes), yStart: .value("Base", minAlt - 10), yEnd: .value("Altitude", u.heightValue(s.alt)))
                            .foregroundStyle(LinearGradient(colors: [Theme.ice.opacity(0.45), Theme.ice.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("Minutes", s.minutes), y: .value("Altitude", u.heightValue(s.alt))).foregroundStyle(Theme.ice).lineStyle(StrokeStyle(lineWidth: 1.6))
                    }
                    .chartYScale(domain: (minAlt - 10)...(maxAlt + 10))
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { v in AxisGridLine(); AxisValueLabel { if let m = v.as(Double.self) { Text(axisTime(m)) } } } }
                    .frame(height: 150)
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Speed").font(.headline)
                    Chart(samples) { s in
                        AreaMark(x: .value("Minutes", s.minutes), y: .value("Speed", s.kind == .run ? u.speedValue(s.speed) : 0))
                            .foregroundStyle(LinearGradient(colors: [Theme.accent.opacity(0.7), Theme.accent.opacity(0.15)], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.stepCenter)
                    }
                    .chartYScale(domain: 0...max(10, u.speedValue(rec.stats.topSpeed) * 1.1))
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { v in AxisGridLine(); AxisValueLabel { if let m = v.as(Double.self) { Text(axisTime(m)) } } } }
                    .frame(height: 120)
                }
            }
            if rec.stats.avgHR != nil {
                let maxHR = model.settings.profile.maxHR
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Heart rate").font(.headline)
                            if rec.heartSource == "health" { Image(systemName: "heart.fill").font(.caption).foregroundStyle(.pink).accessibilityLabel("from Apple Health") }
                            if rec.heartSource == "watch" { Image(systemName: "applewatch").font(.caption).foregroundStyle(.pink).accessibilityLabel("from your Apple Watch") }
                            Spacer()
                            if let a = rec.stats.avgHR, let m = rec.stats.maxHR { Text("avg \(Int(a)) · max \(Int(m)) bpm").font(.caption).foregroundStyle(.secondary) }
                        }
                        Chart(samples.filter { $0.hr != nil }) { s in
                            LineMark(x: .value("Minutes", s.minutes), y: .value("BPM", s.hr ?? 0)).foregroundStyle(.pink).lineStyle(StrokeStyle(lineWidth: 1.4))
                        }
                        .chartYScale(domain: 60...max(160, (rec.stats.maxHR ?? 160) + 10))
                        .chartXAxis(.hidden)
                        .frame(height: 100)
                        HeartZonesView(seconds: HeartRate.zones(points: points, maxHR: maxHR), maxHR: maxHR)
                        Text("Zones are shares of a maximum of \(Int(maxHR)) bpm\(model.settings.profile.measuredMaxHR == nil ? ", estimated" : "").").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func axisTime(_ minutes: Double) -> String {
        minutes >= 60 ? String(format: "%d:%02d", Int(minutes) / 60, Int(minutes) % 60) : "\(Int(minutes))m"
    }

    private func timeline(_ rec: Recording) -> some View {
        let shown = rec.segments.filter { $0.kind != .idle || $0.stats.duration > 600 }
        let visible = showAllSegments ? shown : Array(shown.prefix(12))
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Timeline", trailing: "\(rec.stats.runs) runs · \(rec.stats.lifts) lifts")
            VStack(spacing: 0) {
                ForEach(visible) { seg in
                    Group {
                        if seg.kind == .run {
                            NavigationLink { RunDetailView(recordingID: rec.id, segmentID: seg.id) } label: { SegmentRow(segment: seg, u: u) }.buttonStyle(.plain)
                        } else {
                            SegmentRow(segment: seg, u: u)
                        }
                    }
                    if seg.id != visible.last?.id { Divider().padding(.leading, 52) }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            if shown.count > visible.count {
                Button("Show all \(shown.count)") { showAllSegments = true }.font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity)
            }
        }
    }

    private func actions(_ rec: Recording) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if let shareURL {
                    ShareLink(item: shareURL) { actionLabel("Share card", "square.and.arrow.up") }
                } else {
                    Button { shareURL = ShareCard.render(rec, units: u) } label: { actionLabel("Make share card", "photo") }
                }
                if let gpxURL {
                    ShareLink(item: gpxURL) { actionLabel("Send GPX", "square.and.arrow.up") }
                } else {
                    Button { gpxURL = model.exportGPX(rec) } label: { actionLabel("Export GPX", "doc.badge.arrow.up") }
                }
            }
            if let shareURL, let img = UIImage(contentsOfFile: shareURL.path) {
                Image(uiImage: img).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16)).padding(.top, 4)
            }
        }
        .buttonStyle(.plain)
    }

    private func actionLabel(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct SegmentRow: View {
    var segment: Segment
    var u: Units

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.color(segment.kind).opacity(0.16)).frame(width: 34, height: 34)
                Image(systemName: segment.kind == .run ? "figure.skiing.downhill" : segment.kind == .lift ? "cablecar" : "cup.and.saucer")
                    .font(.footnote.weight(.semibold)).foregroundStyle(segment.kind == .idle ? Color.secondary : Theme.color(segment.kind))
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if segment.kind == .run { DifficultyBadge(difficulty: segment.difficulty, size: 10) }
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Date(timeIntervalSinceReferenceDate: segment.startTime).timeLabel).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if segment.kind == .run { Text(u.speedText(segment.stats.topSpeed)).font(.caption.weight(.semibold)).monospacedDigit() }
            }
            if segment.kind == .run { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private var title: String {
        switch segment.kind {
        case .run: segment.name ?? "Run \(segment.ordinal)"
        case .lift: segment.name ?? "Lift \(segment.ordinal)"
        case .idle: "Break"
        }
    }

    private var subtitle: String {
        switch segment.kind {
        case .run: "Run \(segment.ordinal) · \(u.heightText(segment.stats.vertical)) · \(u.distanceText(segment.stats.distance)) · \(Units.duration(segment.stats.duration))"
        case .lift: "\(u.heightText(segment.stats.vertical)) up · \(Units.duration(segment.stats.duration))"
        case .idle: Units.duration(segment.stats.duration)
        }
    }
}

struct EditDayView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var recording: Recording
    @State private var title = ""

    static let tags = ["Powder", "Packed powder", "Groomed", "Hardpack", "Icy", "Slush", "Variable", "Bluebird", "Storm day", "Windy"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField(recording.resortName ?? "Title", text: $title)
                    Picker("Sport", selection: $recording.sport) { ForEach(Sport.allCases) { Text($0.label).tag($0) } }
                    Picker("Resort", selection: Binding(get: { recording.resortID ?? "" }, set: { id in
                        recording.resortID = id.isEmpty ? nil : id
                        recording.resortName = model.resorts.resort(id)?.name
                    })) {
                        Text("None").tag("")
                        ForEach(model.resorts.resorts.sorted { $0.name < $1.name }) { Text($0.name).tag($0.id) }
                    }
                }
                Section("Conditions") {
                    ForEach(EditDayView.tags, id: \.self) { tag in
                        Button {
                            if let i = recording.conditions.firstIndex(of: tag) { recording.conditions.remove(at: i) } else { recording.conditions.append(tag) }
                        } label: {
                            HStack { Text(tag).foregroundStyle(.primary); Spacer(); if recording.conditions.contains(tag) { Image(systemName: "checkmark") } }
                        }
                    }
                }
                Section("Notes") { TextField("How was it?", text: $recording.notes, axis: .vertical).lineLimit(3...8) }
            }
            .navigationTitle("Edit day").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        // Copy only what this screen edits onto the stored day: anything Health added while the sheet was open must survive.
                        guard var stored = model.day(recording.id) else { dismiss(); return }
                        let before = stored
                        stored.title = title.trimmingCharacters(in: .whitespaces).isEmpty ? nil : title
                        stored.sport = recording.sport
                        stored.resortID = recording.resortID
                        stored.resortName = recording.resortName
                        stored.conditions = recording.conditions
                        stored.notes = recording.notes
                        model.log.update(stored)
                        // The workout in Health carries the sport, title, notes and conditions, so it follows any of them.
                        let changed = before.sport != stored.sport || before.title != stored.title || before.notes != stored.notes || before.conditions != stored.conditions
                        if changed, stored.healthWorkoutID != nil { Task { await model.saveToHealth(stored.id, ask: false, force: true) } }
                        dismiss()
                    }
                }
            }
            .onAppear { title = recording.title ?? "" }
        }
    }
}

struct RunDetailView: View {
    @Environment(AppModel.self) private var model
    var recordingID: UUID
    var segmentID: Int
    @State private var points: [TrackPoint] = []
    @State private var replay: ReplayRequest?

    private var rec: Recording? { model.log.recordings.first { $0.id == recordingID } }
    private var seg: Segment? { rec?.segments.first { $0.id == segmentID } }

    /// Other runs worth racing: the same trail on any day, otherwise the other runs from this day.
    private var rivals: [(Recording, Segment)] {
        guard let rec, let seg else { return [] }
        var out: [(Recording, Segment)] = []
        if let name = seg.name {
            for r in model.log.recordings { for s in r.runs where s.name == name && !(r.id == rec.id && s.id == seg.id) { out.append((r, s)) } }
        }
        if out.isEmpty { out = rec.runs.filter { $0.id != seg.id }.map { (rec, $0) } }
        return Array(out.sorted { $0.1.stats.duration < $1.1.stats.duration }.prefix(12))
    }

    var body: some View {
        let u = model.units
        ScrollView {
            if let rec, let seg {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        DifficultyBadge(difficulty: seg.difficulty, size: 18)
                        Text(seg.name ?? "Run \(seg.ordinal)").font(.largeTitle.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    Text("Run \(seg.ordinal) of \(rec.stats.runs) · \(Date(timeIntervalSinceReferenceDate: seg.startTime).timeLabel)").font(.subheadline).foregroundStyle(.secondary)

                    Map(initialPosition: runRegion(seg).map { .region($0) } ?? .automatic) {
                        ForEach(TrackLines.build(points: points, segments: rec.segments, coloring: .speed, range: seg.range)) { l in
                            MapPolyline(coordinates: l.coords).stroke(l.color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        }
                    }
                    .mapStyle(.standard(elevation: .realistic, emphasis: .muted))
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        StatTile(label: "Vertical", value: u.height(seg.stats.vertical), unit: u.heightUnit, tint: Theme.accent)
                        StatTile(label: "Top speed", value: u.speed(seg.stats.topSpeed), unit: u.speedUnit)
                        StatTile(label: "Avg speed", value: u.speed(seg.stats.avgSpeed), unit: u.speedUnit)
                        StatTile(label: "Distance", value: u.distance(seg.stats.distance), unit: u.distanceUnit)
                        StatTile(label: "Time", value: Units.clock(seg.stats.duration))
                        StatTile(label: "Pitch", value: String(format: "%.0f°", seg.stats.avgPitch), unit: String(format: "max %.0f°", seg.stats.maxPitch))
                    }

                    let s = ChartData.samples(points: points, segments: rec.segments, range: seg.range, target: 160)
                    if s.count > 2 {
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Speed through the run").font(.headline)
                                Chart(s) { p in
                                    AreaMark(x: .value("Seconds", p.minutes * 60), y: .value("Speed", u.speedValue(p.speed)))
                                        .foregroundStyle(LinearGradient(colors: [Theme.accent.opacity(0.5), Theme.accent.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                                    LineMark(x: .value("Seconds", p.minutes * 60), y: .value("Speed", u.speedValue(p.speed))).foregroundStyle(Theme.accent)
                                }
                                .chartYScale(domain: 0...max(10, u.speedValue(seg.stats.topSpeed) * 1.15))
                                .chartXAxisLabel("Seconds")
                                .frame(height: 130)
                            }
                        }
                    }

                    Button {
                        replay = ReplayRequest(
                            title: seg.name ?? "Run \(seg.ordinal)", tracks: [.init(label: "This run", color: Theme.accent, points: Array(points[seg.range]))], segments: [], threeD: false)
                    } label: {
                        Label("Replay this run", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13).background(Theme.glow, in: Capsule()).foregroundStyle(.white)
                    }
                    .disabled(points.isEmpty)

                    if !rivals.isEmpty {
                        HStack { SectionTitle("Race against"); if !model.entitlements.has(.race) { PremiumBadge(tier: .plus) } }
                        VStack(spacing: 0) {
                            ForEach(Array(rivals.enumerated()), id: \.offset) { _, pair in
                                let (r, s) = pair
                                Button {
                                    model.gate(.race) {
                                        let other = model.log.points(for: r.id)
                                        guard s.end < other.count, !points.isEmpty else { return }
                                        replay = ReplayRequest(
                                            title: "Race", tracks: [
                                                .init(label: "This run", color: Theme.accent, points: Array(points[seg.range])),
                                                .init(label: "\(r.start.dayLabel) run \(s.ordinal)", color: Theme.ice, points: Array(other[s.range])),
                                            ], segments: [], threeD: false)
                                    }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(s.name ?? "Run \(s.ordinal)").font(.subheadline.weight(.semibold))
                                            Text("\(r.start.dayLabel) · run \(s.ordinal)").font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        let delta = s.stats.duration - seg.stats.duration
                                        Text(Units.clock(s.stats.duration)).font(.subheadline).monospacedDigit()
                                        Text(String(format: "%+.0fs", delta)).font(.caption.weight(.semibold)).foregroundStyle(delta >= 0 ? .green : .red).frame(width: 48, alignment: .trailing)
                                        Image(systemName: "flag.checkered").foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Divider().padding(.leading, 12)
                            }
                        }
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                }
                .padding(16)
            }
        }
        .background(Theme.page)
        .navigationBarTitleDisplayMode(.inline)
        .task { points = model.log.points(for: recordingID) }
        .fullScreenCover(item: $replay) { ReplayView(request: $0) }
    }

    private func runRegion(_ seg: Segment) -> MKCoordinateRegion? {
        guard !points.isEmpty, seg.end < points.count else { return nil }
        return TrackLines.region(for: Geo.bounds(points[seg.range].map(\.coord)), pad: 0.25)
    }
}
