import MapKit
import SwiftUI

struct RecordView: View {
    @Environment(AppModel.self) private var model
    @State private var camera: MapCameraPosition = .automatic
    @State private var confirmFinish = false
    @State private var showSettings = false
    @State private var follow = true

    private var engine: RecordingEngine { model.engine }
    private var u: Units { model.units }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Group {
                if engine.state == .idle { idle } else if engine.isBlocked { blocked } else { live }
            }
            .background(Theme.page)
            .navigationTitle(engine.state == .idle ? "Powderlog" : "")
            .navigationBarTitleDisplayMode(engine.state == .idle ? .large : .inline)
            .toolbar(engine.state == .idle ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .navigationDestination(item: $model.justFinished) { DayDetailView(recordingID: $0.id) }
        }
    }

    // MARK: Idle

    private var idle: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Ready when you are").font(.title2.weight(.bold)).foregroundStyle(.white)
                    Text("Start before your first lift and leave your phone in your pocket. Runs, lifts and stats are picked out automatically.")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.8))
                    Picker("Sport", selection: Binding(get: { model.settings.sport }, set: { model.settings.sport = $0 })) {
                        ForEach([Sport.ski, .snowboard, .telemark, .splitboard]) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .colorScheme(.dark)
                    Button {
                        model.startRecording()
                    } label: {
                        Label("Start recording", systemImage: "record.circle.fill")
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Theme.glow, in: Capsule()).foregroundStyle(.white)
                    }
                    .accessibilityIdentifier("startRecording")
                }
                .padding(20)
                .background(Theme.night, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

                if model.settings.demoMode {
                    Card {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Demo mode is on").font(.subheadline.weight(.semibold))
                                Text("Recording plays back a simulated day at \(model.resorts.demoResort.name), sped up. Turn it off in Settings to use GPS.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "play.rectangle.on.rectangle").foregroundStyle(Theme.dusk) }
                    }
                }

                if engine.hasRecovery {
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("An earlier recording was interrupted", systemImage: "exclamationmark.triangle").font(.subheadline.weight(.semibold))
                            HStack {
                                Button("Recover it") { model.recoverInterrupted() }.buttonStyle(.borderedProminent)
                                Button("Discard", role: .destructive) { engine.dropRecovery() }.buttonStyle(.bordered)
                            }
                        }
                    }
                }

                if let last = model.log.recordings.first {
                    SectionTitle("Last day out")
                    NavigationLink { DayDetailView(recordingID: last.id) } label: { DayRow(recording: last) }.buttonStyle(.plain)
                    let season = Season(containing: Date())
                    let t = Totals(model.log.recordings(in: season))
                    if t.days > 0 {
                        SectionTitle("Season \(season.label)")
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            StatTile(label: "Days", value: "\(t.days)")
                            StatTile(label: "Vertical", value: u.height(t.vertical), unit: u.heightUnit)
                            StatTile(label: "Runs", value: "\(t.runs)")
                        }
                    }
                } else {
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("No days yet").font(.headline)
                            Text("Load a sample season to see how the logbook, replays and stats look with data in them.").font(.subheadline).foregroundStyle(.secondary)
                            Button {
                                Task { await model.seedSampleSeason() }
                            } label: {
                                if model.seeding { ProgressView() } else { Text("Load sample season") }
                            }
                            .buttonStyle(.bordered).disabled(model.seeding)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: Live

    private var statusText: String {
        if engine.state == .paused { return "Paused" }
        switch engine.currentKind {
        case .run: return engine.currentName.map { "On \($0)" } ?? "On a run"
        case .lift: return engine.currentName.map { "Riding \($0)" } ?? "On a lift"
        // Moving, but neither clearly downhill nor on a lift yet.
        case .idle: return engine.points.isEmpty ? "Waiting for GPS" : engine.currentSpeed >= Segmenter.Config().movingSpeed ? "On the move" : "Standing by"
        }
    }

    // MARK: Cannot record

    /// Shown instead of the live screen when recording was started but location access is off.
    private var blocked: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "location.slash.fill").font(.system(size: 46)).foregroundStyle(Theme.accent)
            Text("Location access is off").font(.title2.weight(.bold))
            Text("Powderlog needs your location to record a day. In Settings, choose Location and allow it while using the app; recording starts as soon as you come back.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                Label("Open Settings", systemImage: "gearshape.fill").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13).background(Theme.glow, in: Capsule()).foregroundStyle(.white)
            }
            .accessibilityIdentifier("openSettings")
            Button("Not now") { model.discardRecording() }.font(.headline).padding(.vertical, 6).accessibilityIdentifier("cancelBlockedRecording")
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var live: some View {
        VStack(spacing: 0) {
            Map(position: $camera) {
                if engine.trail.count > 1 {
                    MapPolyline(coordinates: engine.trail.map(\.cl)).stroke(Theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
                if let p = engine.last {
                    Annotation("", coordinate: p.coord.cl) {
                        Circle().fill(Theme.color(engine.currentKind == .idle ? .run : engine.currentKind)).frame(width: 16, height: 16)
                            .overlay(Circle().stroke(.white, lineWidth: 3)).shadow(radius: 3)
                    }
                }
                if !engine.isSimulated { UserAnnotation() }
            }
            .mapStyle(.standard(elevation: .realistic, emphasis: .muted))
            .mapControls { MapCompass(); MapScaleView() }
            .onMapCameraChange(frequency: .onEnd) { _ in }
            .simultaneousGesture(DragGesture().onChanged { _ in follow = false })
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6) {
                    Circle().fill(engine.state == .paused ? Color.yellow : Theme.color(engine.currentKind == .idle ? .lift : engine.currentKind)).frame(width: 9, height: 9)
                    Text(statusText).font(.subheadline.weight(.semibold))
                    if engine.isSimulated { Text("DEMO").font(.system(size: 9, weight: .heavy)).padding(.horizontal, 5).padding(.vertical, 2).background(Theme.dusk, in: Capsule()).foregroundStyle(.white) }
                }
                .padding(.horizontal, 12).padding(.vertical, 8).background(.regularMaterial, in: Capsule()).padding(12)
                .accessibilityIdentifier("liveStatus")
            }
            .overlay(alignment: .bottomTrailing) {
                if !follow {
                    Button { follow = true; recenter() } label: { Image(systemName: "location.fill").padding(10).background(.regularMaterial, in: Circle()) }.padding(12)
                }
            }
            .onChange(of: engine.trail.count) { _, _ in if follow { recenter() } }
            .frame(maxHeight: .infinity)

            VStack(spacing: 10) {
                if let problem = engine.problem {
                    Label(problem, systemImage: "location.slash").font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("SPEED").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(u.speed(engine.currentSpeed)).font(.system(size: 54, weight: .heavy, design: .rounded)).monospacedDigit().contentTransition(.numericText())
                            Text(u.speedUnit).font(.headline).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("TIME").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        Text(Units.clock(engine.elapsed)).font(.system(.title, design: .rounded).weight(.bold)).monospacedDigit()
                    }
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    StatTile(label: "Vertical", value: u.height(engine.stats.vertical), unit: u.heightUnit, icon: "arrow.down.right")
                    StatTile(label: "Runs", value: "\(engine.stats.runs)", icon: "figure.skiing.downhill")
                    StatTile(label: "Top", value: u.speed(engine.stats.topSpeed), unit: u.speedUnit, icon: "gauge.with.dots.needle.67percent")
                    StatTile(label: "Altitude", value: u.height(engine.last?.alt ?? 0), unit: u.heightUnit, icon: "mountain.2")
                    StatTile(label: "Distance", value: u.distance(engine.stats.distance), unit: u.distanceUnit, icon: "point.topleft.down.to.point.bottomright.curvepath")
                    if let bpm = engine.currentHeartRate {
                        StatTile(label: "Heart", value: String(format: "%.0f", bpm), unit: "bpm", icon: "heart.fill", tint: .pink)
                    } else {
                        StatTile(label: "Lifts", value: "\(engine.stats.lifts)", icon: "cablecar")
                    }
                }
                HStack(spacing: 12) {
                    Button {
                        engine.state == .paused ? engine.resume() : engine.pause()
                    } label: {
                        Label(engine.state == .paused ? "Resume" : "Pause", systemImage: engine.state == .paused ? "play.fill" : "pause.fill")
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13).background(Color(.tertiarySystemFill), in: Capsule())
                    }
                    .foregroundStyle(.primary)
                    Button {
                        confirmFinish = true
                    } label: {
                        Label("Finish", systemImage: "stop.fill").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13).background(Theme.glow, in: Capsule()).foregroundStyle(.white)
                    }
                    .accessibilityIdentifier("finishRecording")
                }
            }
            .padding(14)
            .background(Theme.page)
        }
        .confirmationDialog("Finish this day?", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("Save day") { model.finishRecording() }
            Button("Discard", role: .destructive) { model.discardRecording() }
            Button("Keep recording", role: .cancel) {}
        }
        .onAppear { follow = true; recenter() }
    }

    private func recenter() {
        guard let p = engine.last else { return }
        withAnimation(.easeInOut(duration: 0.6)) {
            camera = .region(MKCoordinateRegion(center: p.coord.cl, latitudinalMeters: 1400, longitudinalMeters: 1400))
        }
    }
}

/// One day in a list: outline thumbnail, name, date and the headline numbers.
struct DayRow: View {
    @Environment(AppModel.self) private var model
    var recording: Recording

    var body: some View {
        let u = model.units
        HStack(spacing: 12) {
            OutlineShape(coords: recording.outline)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: 52, height: 52)
                .padding(6)
                .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(recording.displayName).font(.headline).lineLimit(1)
                    if recording.source == "sample" || recording.source == "demo" {
                        Text(recording.source == "sample" ? "SAMPLE" : "DEMO").font(.system(size: 8, weight: .heavy)).padding(.horizontal, 4).padding(.vertical, 1.5)
                            .background(Color.secondary.opacity(0.18), in: Capsule()).foregroundStyle(.secondary)
                    }
                }
                Text("\(recording.start.dayLabel) · \(recording.sport.label)").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Label("\(recording.stats.runs)", systemImage: "figure.skiing.downhill")
                    Label(u.heightText(recording.stats.vertical), systemImage: "arrow.down.right")
                    Label(u.speedText(recording.stats.topSpeed), systemImage: "gauge.with.dots.needle.67percent")
                }
                .font(.caption.weight(.medium)).foregroundStyle(.secondary).labelStyle(.titleAndIcon).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
