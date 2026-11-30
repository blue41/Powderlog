import SwiftUI

enum WatchTheme {
    static let accent = Color(red: 0.98, green: 0.42, blue: 0.30)
    static let run = Color(red: 0.20, green: 0.58, blue: 0.98)
    static let lift = Color(red: 0.62, green: 0.64, blue: 0.70)

    static func color(_ status: WatchStatus) -> Color {
        if status.phase == .paused { return .yellow }
        switch status.kind {
        case .run: return run
        case .lift: return lift
        case .idle: return status.hasFix ? .green : .orange
        }
    }

    static func icon(_ sport: Sport) -> String {
        switch sport {
        case .snowboard, .splitboard: "figure.snowboarding"
        case .nordic: "figure.skiing.crosscountry"
        case .ski, .telemark: "figure.skiing.downhill"
        }
    }
}

/// Turns the phone's SI values into what the rider reads, in the units chosen on the phone.
struct WatchUnits {
    var metric: Bool

    var speedUnit: String { metric ? "km/h" : "mph" }
    var heightUnit: String { metric ? "m" : "ft" }
    var distanceUnit: String { metric ? "km" : "mi" }

    func speed(_ ms: Double) -> String { String(format: "%.1f", max(0, ms) * (metric ? 3.6 : 2.236936)) }
    func height(_ m: Double) -> String { (m * (metric ? 1 : 3.28084)).rounded().formatted(.number.precision(.fractionLength(0))) }
    func distance(_ m: Double) -> String { String(format: "%.1f", m / (metric ? 1000 : 1609.344)) }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(max(0, t).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct WatchRootView: View {
    @Environment(WatchModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let summary = model.summary {
                SummaryView(status: summary)
            } else if model.status.phase == .idle {
                StartView()
            } else {
                LiveView()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.cameForward() }
        }
    }
}

// MARK: Before a day

private struct StartView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: WatchTheme.icon(model.status.sport)).font(.system(size: 34)).foregroundStyle(WatchTheme.accent)
                Text(model.status.sport.label).font(.headline)
                Button {
                    model.send(.start)
                } label: {
                    if model.busy { ProgressView() } else { Text("Start").font(.headline) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)
                .accessibilityIdentifier("watchStart")
                Text(model.note ?? "Your iPhone records the day. This watch adds heart rate.")
                    .font(.footnote).foregroundStyle(model.note == nil ? Color.secondary : Color.orange).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("Powderlog")
    }
}

// MARK: During a day

private struct LiveView: View {
    var body: some View {
        TabView {
            MetricsPage()
            ControlsPage()
        }
        .tabViewStyle(.verticalPage)
    }
}

private struct MetricsPage: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        let s = model.status
        let u = WatchUnits(metric: s.metric)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(WatchTheme.color(s)).frame(width: 8, height: 8)
                Text(s.headline).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                if s.simulated { Text("DEMO").font(.system(size: 8, weight: .heavy)).padding(.horizontal, 4).padding(.vertical, 1).background(.purple, in: Capsule()) }
            }
            // Keeps a long headline clear of the page dots on the right edge.
            .padding(.trailing, 12)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("watchHeadline")
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(u.speed(s.speed)).font(.system(size: 42, weight: .heavy, design: .rounded)).monospacedDigit().contentTransition(.numericText())
                    .minimumScaleFactor(0.6).lineLimit(1)
                Text(u.speedUnit).font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Speed \(u.speed(s.speed)) \(u.speedUnit)")
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Metric(label: "Vertical", value: u.height(s.vertical), unit: u.heightUnit)
                    Metric(label: "Runs", value: "\(s.runs)")
                }
                GridRow {
                    Metric(label: "Heart", value: model.heartRate.map { String(format: "%.0f", $0) } ?? "--", unit: "bpm", tint: .pink)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Metric(label: "Time", value: WatchUnits.clock(model.elapsed(at: context.date)))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 6)
    }
}

private struct Metric: View {
    var label: String
    var value: String
    var unit: String?
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label.uppercased()).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit().foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.6)
                if let unit { Text(unit).font(.system(size: 10)).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(value) \(unit ?? "")")
    }
}

private struct ControlsPage: View {
    @Environment(WatchModel.self) private var model
    @State private var confirmFinish = false

    var body: some View {
        let paused = model.status.phase == .paused
        VStack(spacing: 8) {
            Button {
                model.send(paused ? .resume : .pause)
            } label: {
                Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill").frame(maxWidth: .infinity)
            }
            .tint(.yellow)
            .accessibilityIdentifier("watchPause")
            Button {
                confirmFinish = true
            } label: {
                Label("Finish", systemImage: "stop.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("watchFinish")
            if let note = model.note { Text(note).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center) }
        }
        .disabled(model.busy)
        .padding(.horizontal, 6)
        .confirmationDialog("Finish this day?", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("Save day") { model.send(.finish) }
            Button("Discard", role: .destructive) { model.send(.discard) }
            Button("Keep recording", role: .cancel) {}
        }
    }
}

// MARK: After a day

private struct SummaryView: View {
    @Environment(WatchModel.self) private var model
    var status: WatchStatus

    private var title: String {
        switch status.ended {
        case .discarded: "Discarded"
        case .tooShort: "Too short to save"
        default: "Saved on iPhone"
        }
    }

    var body: some View {
        let u = WatchUnits(metric: status.metric)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: status.ended == .saved ? "checkmark.circle.fill" : "xmark.circle")
                    .font(.headline).foregroundStyle(status.ended == .saved ? Color.green : Color.secondary)
                if status.ended == .saved {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                        GridRow {
                            Metric(label: "Runs", value: "\(status.runs)")
                            Metric(label: "Vertical", value: u.height(status.vertical), unit: u.heightUnit)
                        }
                        GridRow {
                            Metric(label: "Top", value: u.speed(status.topSpeed), unit: u.speedUnit)
                            Metric(label: "Time", value: WatchUnits.clock(status.elapsed))
                        }
                        if model.averageHeart != nil || model.energy != nil {
                            GridRow {
                                Metric(label: "Avg heart", value: model.averageHeart.map { String(format: "%.0f", $0) } ?? "--", unit: "bpm", tint: .pink)
                                Metric(label: "Energy", value: model.energy.map { String(format: "%.0f", $0) } ?? "--", unit: "kcal")
                            }
                        }
                    }
                }
                Button("Done") { model.dismissSummary() }.accessibilityIdentifier("watchDone")
            }
            .padding(.horizontal, 6)
        }
    }
}
