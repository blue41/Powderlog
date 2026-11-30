import Combine
import MapKit
import SwiftUI

struct ReplayRequest: Identifiable {
    struct Track: Identifiable {
        var id = UUID()
        var label: String
        var color: Color
        var points: [TrackPoint]

        var duration: TimeInterval { guard let a = points.first, let b = points.last else { return 0 }; return b.t - a.t }

        /// Index of the last point at or before `time` seconds from the track's start.
        func index(at time: TimeInterval) -> Int {
            guard let first = points.first else { return 0 }
            let target = first.t + time
            var lo = 0, hi = points.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if points[mid].t <= target { lo = mid } else { hi = mid - 1 }
            }
            return lo
        }

        /// Interpolated position at `time` seconds from the track's start.
        func position(at time: TimeInterval) -> Coord? {
            guard !points.isEmpty else { return nil }
            let i = index(at: time)
            guard i + 1 < points.count else { return points[i].coord }
            let a = points[i], b = points[i + 1]
            let f = b.t > a.t ? max(0, min(1, (points[0].t + time - a.t) / (b.t - a.t))) : 0
            return Geo.lerp(a.coord, b.coord, f)
        }
    }

    var id = UUID()
    var title: String
    var tracks: [Track]
    /// Segments of the first track, used to label what is happening and to hurry through lifts.
    var segments: [Segment]
    var threeD: Bool
}

/// Plays a day or a run back on the map, in plan view or flying over 3D terrain. With two tracks it is a race.
struct ReplayView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var request: ReplayRequest

    @State private var time: TimeInterval = 0
    @State private var playing = true
    @State private var rate: Double = 30
    @State private var threeD = false
    @State private var skipLifts = true
    @State private var camera: MapCameraPosition = .automatic
    @State private var heading: Double = 0
    @State private var tick = 0
    @State private var cumulative: [[Double]] = []
    @State private var full: [[CLLocationCoordinate2D]] = []
    /// The playback panel reduced to one row, so it leaves the view clear. It starts that way in 3D.
    @State private var compact = false
    /// Tapping the map hides every control, like a video player; tapping again brings them back.
    @State private var controlsHidden = false

    private let clock = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    private var duration: TimeInterval { request.tracks.map(\.duration).max() ?? 0 }
    private var isRace: Bool { request.tracks.count > 1 }
    private var lead: ReplayRequest.Track? { request.tracks.first }
    private var u: Units { model.units }

    private var currentSegment: Segment? {
        guard let lead, !request.segments.isEmpty else { return nil }
        let i = lead.index(at: time)
        return request.segments.first { $0.start <= i && i <= $0.end }
    }

    var body: some View {
        Map(position: $camera) {
                ForEach(Array(request.tracks.enumerated()), id: \.offset) { n, track in
                    if n < full.count {
                        MapPolyline(coordinates: full[n]).stroke(track.color.opacity(0.28), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                    let done = progress(track)
                    if done.count > 1 { MapPolyline(coordinates: done).stroke(track.color, style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round)) }
                    if let p = track.position(at: min(time, track.duration)) {
                        Annotation(isRace ? track.label : "", coordinate: p.cl) {
                            Circle().fill(track.color).frame(width: 18, height: 18).overlay(Circle().stroke(.white, lineWidth: 3)).shadow(radius: 4)
                        }
                    }
                }
        }
        .mapStyle(threeD ? .hybrid(elevation: .realistic) : .standard(elevation: .realistic, emphasis: .muted))
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { controlsHidden.toggle() } }
        // As insets, not an overlay: the map still fills the screen, but it keeps the rider centred in the part
        // the controls leave free instead of underneath them.
        .safeAreaInset(edge: .top, spacing: 0) { if !controlsHidden { topBar.transition(.move(edge: .top).combined(with: .opacity)) } }
        .safeAreaInset(edge: .bottom, spacing: 0) { if !controlsHidden { hud.transition(.move(edge: .bottom).combined(with: .opacity)) } }
        .onAppear(perform: prepare)
        .onReceive(clock) { _ in advance() }
        .statusBarHidden()
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "xmark").font(.headline).padding(11).background(.regularMaterial, in: Circle()) }
                .accessibilityLabel("Close replay").accessibilityIdentifier("closeReplay")
            Spacer()
            Text(request.title).font(.subheadline.weight(.semibold)).lineLimit(1).padding(.horizontal, 12).padding(.vertical, 8).background(.regularMaterial, in: Capsule())
            Spacer()
            Button {
                if threeD { threeD = false; compact = false; fit() } else { model.gate(.replay3D) { threeD = true; compact = true; follow(force: true) } }
            } label: { Text(threeD ? "2D" : "3D").font(.subheadline.weight(.bold)).frame(width: 42, height: 42).background(.regularMaterial, in: Circle()) }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14).padding(.top, 8)
    }

    private var playButton: some View {
        Button {
            if time >= duration { time = 0 }
            playing.toggle()
        } label: {
            Image(systemName: playing ? "pause.fill" : "play.fill").font(compact ? .headline : .title2).frame(width: compact ? 38 : 52, height: compact ? 38 : 52)
                .background(Theme.glow, in: Circle()).foregroundStyle(.white)
        }
        .accessibilityLabel(playing ? "Pause" : "Play")
    }

    private var scrubber: some View {
        Slider(value: Binding(get: { time }, set: { time = $0; tick = 0; follow(force: true) }), in: 0...max(1, duration)).tint(Theme.accent)
    }

    private var rateMenu: some View {
        Menu {
            ForEach([1.0, 4, 10, 30, 60, 120], id: \.self) { r in Button("\(Int(r))×") { rate = r } }
            if !request.segments.isEmpty { Toggle("Hurry through lifts", isOn: $skipLifts) }
        } label: { Text("\(Int(rate))×").font(.subheadline.weight(.bold)).monospacedDigit().frame(minWidth: 40) }
    }

    private var sizeButton: some View {
        Button { withAnimation(.easeInOut(duration: 0.2)) { compact.toggle() } } label: {
            Image(systemName: compact ? "chevron.up" : "chevron.down").font(.subheadline.weight(.bold)).frame(width: 34, height: 34)
        }
        .accessibilityLabel(compact ? "Show stats" : "Hide stats").accessibilityIdentifier("replayPanelSize")
    }

    /// Playback controls. Compact is one row: play, scrubber, speed. Full adds the stats above it.
    @ViewBuilder
    private var hud: some View {
        if compact {
            HStack(spacing: 8) {
                playButton
                scrubber
                rateMenu
                sizeButton
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .padding(.horizontal, 10).padding(.bottom, 4)
        } else {
            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    Group { if isRace { raceStrip } else { soloStrip } }
                    sizeButton
                }
                scrubber
                HStack {
                    Text(Units.clock(time)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button { time = 0; playing = true } label: { Image(systemName: "backward.end.fill") }
                    playButton
                    rateMenu
                    Spacer()
                    Text(Units.clock(duration)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 10).padding(.bottom, 6)
        }
    }

    private var soloStrip: some View {
        let i = lead?.index(at: time) ?? 0
        let p = lead?.points[safe: i]
        return VStack(alignment: .leading, spacing: 8) {
            if let seg = currentSegment {
                HStack(spacing: 6) {
                    Circle().fill(Theme.color(seg.kind)).frame(width: 8, height: 8)
                    Text(seg.kind == .run ? (seg.name ?? "Run \(seg.ordinal)") : seg.kind == .lift ? (seg.name ?? "Lift") : "Break").font(.subheadline.weight(.semibold))
                    Spacer()
                    if let p { Text(p.date.timeLabel).font(.caption).foregroundStyle(.secondary) }
                }
            }
            HStack {
                readout("Speed", u.speed(max(0, p?.speed ?? 0)), u.speedUnit)
                Spacer()
                readout("Altitude", u.height(p?.alt ?? 0), u.heightUnit)
                Spacer()
                readout("Vertical", u.height(cumulative.first?[safe: i] ?? 0), u.heightUnit)
            }
        }
    }

    private var raceStrip: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(Array(request.tracks.enumerated()), id: \.offset) { n, track in
                let i = track.index(at: min(time, track.duration))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) { Circle().fill(track.color).frame(width: 8, height: 8); Text(track.label).font(.caption.weight(.semibold)).lineLimit(1) }
                    Text(u.speedText(max(0, track.points[safe: i]?.speed ?? 0))).font(.headline).monospacedDigit()
                    Text(time >= track.duration ? "Finished \(Units.clock(track.duration))" : "\(u.heightText(cumulative[safe: n]?[safe: i] ?? 0)) down")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .trailing, spacing: 3) {
                Text("GAP").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text(gapText).font(.headline).monospacedDigit()
            }
        }
    }

    /// How far ahead the first track is, measured in vertical descended at the same elapsed time.
    private var gapText: String {
        guard request.tracks.count > 1, cumulative.count > 1 else { return "–" }
        let a = request.tracks[0], b = request.tracks[1]
        let va = cumulative[0][safe: a.index(at: min(time, a.duration))] ?? 0
        let vb = cumulative[1][safe: b.index(at: min(time, b.duration))] ?? 0
        let d = va - vb
        return (d >= 0 ? "+" : "−") + u.heightText(abs(d))
    }

    private func readout(_ label: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Playback

    private func prepare() {
        threeD = request.threeD
        compact = request.threeD
        // The 3D camera needs time for terrain to load, so it starts slower than the plan view.
        rate = duration > 1800 ? (request.threeD ? 20 : 60) : duration > 300 ? 10 : 4
        full = request.tracks.map { t in
            let step = max(1, t.points.count / 1500)
            return stride(from: 0, to: t.points.count, by: step).map { t.points[$0].coord.cl }
        }
        // Metres descended so far at each point, so the HUD can show a running vertical.
        cumulative = request.tracks.map { t in
            let alt = Segmenter.smooth(t.points.map(\.alt), times: t.points.map(\.t), halfWidth: 8)
            var sum = 0.0
            var out = [Double](repeating: 0, count: alt.count)
            for i in alt.indices.dropFirst() { sum += max(0, alt[i - 1] - alt[i]); out[i] = sum }
            return out
        }
        fit()
    }

    private func progress(_ track: ReplayRequest.Track) -> [CLLocationCoordinate2D] {
        let end = track.index(at: min(time, track.duration))
        guard end > 0 else { return [] }
        // Only the recent stretch is drawn bright; it keeps the polyline short and reads as a comet tail.
        let start = max(0, end - 220)
        let step = max(1, (end - start) / 200)
        var out = stride(from: start, through: end, by: step).map { track.points[$0].coord.cl }
        if let p = track.position(at: min(time, track.duration)) { out.append(p.cl) }
        return out
    }

    private func advance() {
        guard playing else { return }
        var r = rate
        if skipLifts, let seg = currentSegment, seg.kind != .run { r *= 6 }
        time = min(duration, time + 0.05 * r)
        if time >= duration { playing = false }
        tick += 1
        follow(force: false)
    }

    private func fit() {
        let all = request.tracks.flatMap { $0.points.map(\.coord) }
        if let region = TrackLines.region(for: Geo.bounds(all), pad: 0.25) { camera = .region(region) }
    }

    private func follow(force: Bool) {
        guard threeD, let lead, tick % 4 == 0 || force else { return }
        guard let here = lead.position(at: min(time, lead.duration)) else { return }
        // Look along the direction of travel, eased so the camera does not snap around on each turn.
        if let ahead = lead.position(at: min(lead.duration, time + max(6, rate * 0.6))), Geo.distance(here, ahead) > 8 {
            let target = Geo.bearing(here, ahead)
            var diff = target - heading
            if diff > 180 { diff -= 360 } else if diff < -180 { diff += 360 }
            heading = (heading + diff * (force ? 1 : 0.18)).truncatingRemainder(dividingBy: 360)
        }
        let cam = MapCamera(centerCoordinate: here.cl, distance: 1100, heading: heading, pitch: 64)
        if force { camera = .camera(cam) } else { withAnimation(.linear(duration: 0.22)) { camera = .camera(cam) } }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
