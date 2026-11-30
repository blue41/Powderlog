import MapKit
import SwiftUI

/// The interactive trail map: trails by difficulty, lifts, where you are, where you have been, and friends.
struct TrailMapView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    var resort: Resort
    var map: ResortMap
    @State var threeD: Bool

    @State private var camera: MapCameraPosition = .automatic
    @State private var selected: Trail?
    @State private var selectedLift: Lift?
    @State private var showTracks = true
    @State private var showFriends = true
    @State private var friends: [Friend] = []
    @State private var tracks: [[CLLocationCoordinate2D]] = []
    @State private var heading = 0.0
    @State private var locator = CLLocationManager()

    private var u: Units { model.units }

    var body: some View {
        MapReader { proxy in
            Map(position: $camera) {
                if showTracks {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { _, t in
                        MapPolyline(coordinates: t).stroke(Theme.accent.opacity(0.35), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                    }
                }
                ForEach(map.trails) { t in
                    MapPolyline(coordinates: t.coords.map(\.cl))
                        .stroke(Theme.mapColor(t.difficulty, darkBackground: threeD || scheme == .dark), style: StrokeStyle(lineWidth: selected?.name == t.name && !t.name.isEmpty || selected?.id == t.id ? 6 : 2.6, lineCap: .round, lineJoin: .round))
                }
                ForEach(map.lifts) { l in
                    MapPolyline(coordinates: l.coords.map(\.cl)).stroke((threeD || scheme == .dark ? Color.white : Color.black).opacity(0.85), style: StrokeStyle(lineWidth: selectedLift?.id == l.id ? 4 : 2, dash: [7, 4]))
                    if let top = l.coords.last {
                        Annotation(l.name, coordinate: top.cl, anchor: .center) {
                            Image(systemName: "cablecar.fill").font(.system(size: 9)).padding(4).background(.regularMaterial, in: Circle())
                        }
                    }
                }
                if showFriends {
                    ForEach(friends.filter { $0.position != nil }) { f in
                        Annotation(model.friendsService.isSimulated ? "\(f.name) (demo)" : f.name, coordinate: f.position!.cl) {
                            Text(String(f.name.prefix(1))).font(.caption.weight(.bold)).foregroundStyle(.white).frame(width: 26, height: 26)
                                .background(Theme.heat(Double(f.color) / 5), in: Circle()).overlay(Circle().stroke(.white, lineWidth: 2))
                        }
                    }
                }
                UserAnnotation()
            }
            .mapStyle(threeD ? .hybrid(elevation: .realistic) : .standard(elevation: .realistic, emphasis: .muted))
            .mapControls { MapCompass(); MapScaleView() }
            .onTapGesture { point in
                guard let c = proxy.convert(point, from: .local) else { return }
                pick(Coord(c))
            }
        }
        .overlay(alignment: .topLeading) { layerButtons }
        .overlay(alignment: .bottom) { VStack(spacing: 8) { infoCard; legend } .padding(.horizontal, 10).padding(.bottom, 8) }
        .navigationTitle(resort.name).navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .task {
            setCamera()
            tracks = model.log.recordings.filter { $0.resortID == resort.id }.prefix(20).map { $0.outline.map(\.cl) }
            friends = await model.friendsService.friends(on: map)
            if !model.settings.demoMode, locator.authorizationStatus == .notDetermined { locator.requestWhenInUseAuthorization() }
        }
        .onChange(of: threeD) { _, _ in setCamera() }
    }

    private var layerButtons: some View {
        VStack(spacing: 8) {
            Button {
                if threeD { threeD = false } else { model.gate(.replay3D) { threeD = true } }
            } label: { Text(threeD ? "2D" : "3D").font(.footnote.weight(.bold)).frame(width: 40, height: 40).background(.regularMaterial, in: Circle()) }
                .accessibilityLabel(threeD ? "Flat map" : "3D map")
            if threeD {
                Button { heading += 90; setCamera() } label: { Image(systemName: "arrow.triangle.2.circlepath").frame(width: 40, height: 40).background(.regularMaterial, in: Circle()) }
                    .accessibilityLabel("Rotate")
            }
            Button { showTracks.toggle() } label: {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").frame(width: 40, height: 40)
                    .background(showTracks ? AnyShapeStyle(Theme.accent.opacity(0.9)) : AnyShapeStyle(.regularMaterial), in: Circle()).foregroundStyle(showTracks ? .white : .primary)
            }
            .accessibilityLabel("My past tracks")
            Button { showFriends.toggle() } label: {
                Image(systemName: "person.2.fill").frame(width: 40, height: 40)
                    .background(showFriends ? AnyShapeStyle(Theme.accent.opacity(0.9)) : AnyShapeStyle(.regularMaterial), in: Circle()).foregroundStyle(showFriends ? .white : .primary)
            }
            .accessibilityLabel("Friends")
        }
        .foregroundStyle(.primary)
        .padding(10)
    }

    @ViewBuilder
    private var infoCard: some View {
        if let t = selected {
            let parts = map.trails.filter { !t.name.isEmpty && $0.name == t.name }
            let length = parts.isEmpty ? t.length : parts.reduce(0) { $0 + $1.length }
            let vertical = parts.isEmpty ? t.vertical : parts.reduce(0) { $0 + $1.vertical }
            let ridden = model.log.recordings.reduce(0) { $0 + $1.runs.filter { !t.name.isEmpty && $0.name == t.name }.count }
            HStack(spacing: 12) {
                DifficultyBadge(difficulty: t.difficulty, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.name.isEmpty ? "Unnamed trail" : t.name).font(.headline)
                    Text(
                        [t.difficulty.label, u.distanceText(length), vertical > 0 ? "\(u.heightText(vertical)) drop" : nil, vertical > 0 ? String(format: "%.0f° avg", atan2(vertical, max(1, length)) * 180 / .pi) : nil]
                            .compactMap { $0 }.joined(separator: " · ")
                    ).font(.caption).foregroundStyle(.secondary)
                    if ridden > 0 { Text("You have skied this \(ridden) time\(ridden == 1 ? "" : "s")").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent) }
                }
                Spacer()
                Button { selected = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
            }
            .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else if let l = selectedLift {
            HStack(spacing: 12) {
                Image(systemName: "cablecar.fill").font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.name).font(.headline)
                    Text([l.kindLabel, l.vertical > 0 ? "\(u.heightText(l.vertical)) rise" : nil, u.distanceText(l.length)].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { selectedLift = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
            }
            .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var legend: some View {
        HStack(spacing: 10) {
            ForEach([Difficulty.easy, .intermediate, .advanced, .expert], id: \.self) { d in
                HStack(spacing: 4) { DifficultyBadge(difficulty: d, size: 9); Text(d == .intermediate ? "Medium" : d.label).font(.caption2).lineLimit(1).fixedSize() }
            }
            Spacer(minLength: 0)
            Text("© OpenStreetMap").font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 12).padding(.vertical, 7).background(.regularMaterial, in: Capsule())
    }

    /// Selects whichever trail or lift is closest to the tap, within reach of a fingertip.
    private func pick(_ c: Coord) {
        var best: (Double, Trail?, Lift?) = (60, nil, nil)
        for t in map.trails {
            let d = Geo.distanceToLine(c, t.coords)
            if d < best.0 { best = (d, t, nil) }
        }
        for l in map.lifts {
            let d = Geo.distanceToLine(c, l.coords)
            if d < best.0 { best = (d, nil, l) }
        }
        withAnimation(.easeOut(duration: 0.2)) { selected = best.1; selectedLift = best.2 }
    }

    private func setCamera() {
        guard let b = map.bounds else {
            camera = .region(MKCoordinateRegion(center: resort.coord.cl, latitudinalMeters: 6000, longitudinalMeters: 6000))
            return
        }
        let size = max(Geo.distance(Coord(lat: b.minLat, lon: b.minLon), Coord(lat: b.maxLat, lon: b.minLon)), Geo.distance(Coord(lat: b.minLat, lon: b.minLon), Coord(lat: b.minLat, lon: b.maxLon)))
        withAnimation(.easeInOut(duration: 0.8)) {
            if threeD {
                camera = .camera(MapCamera(centerCoordinate: b.center.cl, distance: max(2500, size * 1.9), heading: heading, pitch: 62))
            } else {
                camera = TrackLines.region(for: b, pad: 0.12).map { .region($0) } ?? .automatic
            }
        }
    }
}
