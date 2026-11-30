import Charts
import MapKit
import SwiftUI

enum TerrainOverlay: String, CaseIterable, Identifiable {
    case none, steepness, snow, firstLight
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: "None"
        case .steepness: "Slope angle"
        case .snow: "Snow preservation"
        case .firstLight: "First light"
        }
    }
}

struct SavedArea: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var grid: TerrainGrid
    var saved = Date()

    static var url: URL { Disk.root.appendingPathComponent("areas.json") }
    static func load() -> [SavedArea] { Disk.read([SavedArea].self, url) ?? [] }
    static func store(_ a: [SavedArea]) { Disk.write(a, url) }
}

/// A map for everything off the logbook: where you have been, what the terrain is like, and where you might go.
struct ExploreView: View {
    @Environment(AppModel.self) private var model
    @State private var camera: MapCameraPosition = .automatic
    @State private var region: MKCoordinateRegion?
    @State private var heatmap = false
    @State private var overlay: TerrainOverlay = .none
    @State private var grid: TerrainGrid?
    @State private var cells: [TerrainGrid.Cell] = []
    @State private var analysing = false
    @State private var message: String?
    @State private var planning = false
    @State private var draft: [Coord] = []
    @State private var dense: [Coord] = []
    @State private var denseElevs: [Double] = []
    @State private var fetchingProfile = false
    @State private var showLibrary = false
    @State private var naming: Naming?
    @State private var nameText = ""
    @State private var areas: [SavedArea] = SavedArea.load()
    @State private var tracks: [[CLLocationCoordinate2D]] = []
    @State private var started = false

    enum Naming: String, Identifiable { case pin, route, area; var id: String { rawValue } }

    private var u: Units { model.units }
    private var profile: RouteProfile { RouteProfile(coords: dense, elevs: denseElevs) }

    var body: some View {
        NavigationStack {
            MapReader { proxy in
                Map(position: $camera) {
                    if overlay != .none, let grid { overlayContent(grid) }
                    if heatmap {
                        ForEach(Array(tracks.enumerated()), id: \.offset) { _, t in
                            // Faint and thin, so only ground covered on many days builds up to a solid colour.
                            MapPolyline(coordinates: t).stroke(Color.orange.opacity(0.16), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        }
                    }
                    ForEach(model.library.routes) { r in
                        MapPolyline(coordinates: r.coords.map(\.cl)).stroke(Theme.dusk, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                    ForEach(model.library.pins) { p in Marker(p.name, systemImage: p.icon, coordinate: p.coord.cl).tint(Theme.dusk) }
                    draftContent
                }
                .mapStyle(.hybrid(elevation: .realistic))
                .mapControls { MapCompass(); MapScaleView() }
                .onMapCameraChange(frequency: .onEnd) { region = $0.region }
                .onTapGesture { point in
                    guard planning, let c = proxy.convert(point, from: .local) else { return }
                    draft.append(Coord(c))
                    Task { await refreshProfile() }
                }
            }
            .overlay(alignment: .center) { if !planning { Image(systemName: "plus").font(.title3.weight(.light)).foregroundStyle(.white.opacity(0.8)).shadow(radius: 2).allowsHitTesting(false) } }
            .overlay(alignment: .top) {
                if let message { Text(message).font(.footnote).padding(.horizontal, 12).padding(.vertical, 7).background(.regularMaterial, in: Capsule()).padding(.top, 8) }
                else if analysing { Label("Reading terrain…", systemImage: "square.3.layers.3d").font(.footnote).padding(.horizontal, 12).padding(.vertical, 7).background(.regularMaterial, in: Capsule()).padding(.top, 8) }
            }
            .overlay(alignment: .bottom) { if planning { planner } else { bottomBar } }
            .navigationTitle("Explore").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { showLibrary = true } label: { Label("Library", systemImage: "books.vertical") } }
                ToolbarItem(placement: .topBarTrailing) { layersMenu }
            }
            .sheet(isPresented: $showLibrary) { LibraryView { c in focus(c) } }
            .alert(naming == .pin ? "Name this pin" : naming == .route ? "Name this route" : "Name this area", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField("Name", text: $nameText)
                Button("Save") { commitName() }
                Button("Cancel", role: .cancel) {}
            }
            .task {
                if !started { started = true; startCamera() }
                tracks = model.log.recordings.map { $0.outline.map(\.cl) }
            }
            .onChange(of: model.log.recordings.count) { _, _ in tracks = model.log.recordings.map { $0.outline.map(\.cl) } }
        }
    }

    // MARK: Map content

    @MapContentBuilder
    private func overlayContent(_ grid: TerrainGrid) -> some MapContent {
        let dLat = (grid.bounds.maxLat - grid.bounds.minLat) / Double(grid.rows - 1) / 2
        let dLon = (grid.bounds.maxLon - grid.bounds.minLon) / Double(grid.cols - 1) / 2
        let lo = grid.elevs.min() ?? 0, hi = grid.elevs.max() ?? 1
        let north = grid.bounds.center.lat >= 0
        ForEach(cells, id: \.self) { cell in
            let c = grid.coord(row: cell.row, col: cell.col)
            let color: Color = {
                switch overlay {
                case .steepness: return Theme.slope(cell.slope)
                case .snow: return Theme.heat(1 - TerrainGrid.snowPreservation(cell, minElev: lo, maxElev: hi, northernHemisphere: north))
                case .firstLight: return Color(hue: 0.12, saturation: 0.9, brightness: 1).opacity(TerrainGrid.firstLight(cell))
                case .none: return .clear
                }
            }()
            MapPolygon(coordinates: [
                .init(latitude: c.lat - dLat, longitude: c.lon - dLon), .init(latitude: c.lat - dLat, longitude: c.lon + dLon),
                .init(latitude: c.lat + dLat, longitude: c.lon + dLon), .init(latitude: c.lat + dLat, longitude: c.lon - dLon),
            ])
            .foregroundStyle(color.opacity(overlay == .firstLight ? 0.55 : 0.5))
        }
    }

    @MapContentBuilder
    private var draftContent: some MapContent {
        if dense.count > 1, denseElevs.count == dense.count {
            ForEach(0..<(dense.count - 1), id: \.self) { i in
                let grade = profile.legs[safe: i]?.grade ?? 0
                MapPolyline(coordinates: [dense[i].cl, dense[i + 1].cl])
                    .stroke(abs(grade) < 15 ? Color.white : Theme.slope(grade), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
        } else if draft.count > 1 {
            MapPolyline(coordinates: draft.map(\.cl)).stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [6, 5]))
        }
        ForEach(Array(draft.enumerated()), id: \.offset) { i, c in
            Annotation("", coordinate: c.cl) {
                Circle().fill(i == 0 ? Theme.pine : Color.white).frame(width: 12, height: 12).overlay(Circle().stroke(.black.opacity(0.5), lineWidth: 1))
            }
        }
    }

    // MARK: Controls

    private var layersMenu: some View {
        Menu {
            Toggle(isOn: Binding(get: { heatmap }, set: { on in if on { model.gate(.heatmap) { heatmap = true } } else { heatmap = false } })) {
                Label("My heatmap", systemImage: "flame")
            }
            Picker("Terrain overlay", selection: Binding(get: { overlay }, set: { o in
                if o == .none { overlay = .none } else { model.gate(.terrainOverlays) { overlay = o; if grid == nil { Task { await analyse() } } } }
            })) {
                ForEach(TerrainOverlay.allCases) { Text($0.label).tag($0) }
            }
            Button { model.gate(.terrainOverlays) { Task { await analyse() } } } label: { Label("Read terrain for this view", systemImage: "arrow.clockwise") }
            if grid != nil {
                Button { model.gate(.customOffline) { nameText = ""; naming = .area } } label: { Label("Save this area offline", systemImage: "arrow.down.circle") }
            }
            if !areas.isEmpty {
                Menu("Offline areas") {
                    ForEach(areas) { a in Button(a.name) { show(a) } }
                    Button("Remove all", role: .destructive) { areas = []; SavedArea.store([]) }
                }
            }
        } label: { Label("Layers", systemImage: "square.3.layers.3d") }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if overlay != .none { overlayLegend }
            HStack(spacing: 10) {
                Button { nameText = ""; naming = .pin } label: { barLabel("Drop pin", "mappin.and.ellipse") }
                Button { model.gate(.routePlanner) { planning = true; message = "Tap the map to add points" } } label: {
                    HStack(spacing: 5) { barLabel("Plan route", "point.topleft.down.to.point.bottomright.curvepath"); if !model.entitlements.has(.routePlanner) { PremiumBadge(tier: .explore) } }
                }
                .accessibilityIdentifier("planRoute")
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
    }

    private func barLabel(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon).font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 10).background(.regularMaterial, in: Capsule()).foregroundStyle(.primary)
    }

    private var overlayLegend: some View {
        HStack(spacing: 8) {
            Text(overlay.label).font(.caption.weight(.semibold))
            switch overlay {
            case .steepness:
                ForEach([("15–25°", Color.green), ("25–30°", .yellow), ("30–35°", .orange), ("35–40°", .red), ("40°+", .purple)], id: \.0) { l, c in
                    HStack(spacing: 3) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10); Text(l).font(.system(size: 9)) }
                }
            case .snow:
                Text("holds").font(.system(size: 9)); LinearGradient(colors: [Theme.heat(0), Theme.heat(0.5), Theme.heat(1)], startPoint: .leading, endPoint: .trailing).frame(width: 70, height: 8).clipShape(Capsule()); Text("melts").font(.system(size: 9))
            case .firstLight:
                Text("late").font(.system(size: 9)); LinearGradient(colors: [.clear, .yellow], startPoint: .leading, endPoint: .trailing).frame(width: 70, height: 8).clipShape(Capsule()); Text("early").font(.system(size: 9))
            case .none: EmptyView()
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7).background(.regularMaterial, in: Capsule())
    }

    private var planner: some View {
        let p = profile
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Route planner").font(.headline)
                if fetchingProfile { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { planning = false; message = nil; draft = []; dense = []; denseElevs = [] }.font(.subheadline.weight(.semibold))
            }
            if dense.count > 1, denseElevs.count == dense.count {
                HStack {
                    planStat("Distance", u.distanceText(p.distance))
                    planStat("Climb", u.heightText(p.ascent))
                    planStat("Descent", u.heightText(p.descent))
                    planStat("Steepest", String(format: "%.0f°", p.maxGrade))
                }
                Chart(Array(dense.indices), id: \.self) { i in
                    AreaMark(x: .value("Distance", u.distanceValue(p.cumulative[i])), yStart: .value("Base", u.heightValue((denseElevs.min() ?? 0) - 10)), yEnd: .value("Elevation", u.heightValue(denseElevs[i])))
                        .foregroundStyle(Theme.dusk.opacity(0.25))
                    LineMark(x: .value("Distance", u.distanceValue(p.cumulative[i])), y: .value("Elevation", u.heightValue(denseElevs[i]))).foregroundStyle(Theme.dusk)
                }
                .chartYScale(domain: u.heightValue((denseElevs.min() ?? 0) - 10)...u.heightValue((denseElevs.max() ?? 1) + 10))
                .frame(height: 90)
                Text("Line colour is slope angle: white under 15°, then green, yellow, orange, red, purple above 40°. Elevation is from a 90 m model, so short steep steps are smoothed out.")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Text(draft.isEmpty ? "Tap the map to place the first point." : draft.count == 1 ? "Tap again to draw the first leg." : "Fetching elevation…").font(.subheadline).foregroundStyle(.secondary)
            }
            HStack {
                Button { if !draft.isEmpty { draft.removeLast(); Task { await refreshProfile() } } } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(draft.isEmpty)
                Button(role: .destructive) { draft = []; dense = []; denseElevs = [] } label: { Label("Clear", systemImage: "trash") }.disabled(draft.isEmpty)
                Spacer()
                Button { nameText = ""; naming = .route } label: { Label("Save", systemImage: "square.and.arrow.down") }.buttonStyle(.borderedProminent).disabled(draft.count < 2)
            }
            .font(.subheadline)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 10).padding(.bottom, 8)
    }

    private func planStat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased()).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Actions

    private func startCamera() {
        let b = model.log.recordings.first?.bounds ?? Geo.bounds([Geo.offset(model.resorts.demoResort.coord, metres: 2500, bearing: 45), Geo.offset(model.resorts.demoResort.coord, metres: 2500, bearing: 225)])
        if let r = TrackLines.region(for: b, pad: 0.5) { camera = .region(r); region = r }
    }

    private func focus(_ c: Coord) {
        camera = .region(MKCoordinateRegion(center: c.cl, latitudinalMeters: 3000, longitudinalMeters: 3000))
    }

    private func show(_ a: SavedArea) {
        grid = a.grid
        cells = a.grid.cells()
        if overlay == .none { overlay = .steepness }
        if let r = TrackLines.region(for: a.grid.bounds, pad: 0.05) { camera = .region(r) }
    }

    /// Samples elevation across the visible map and derives slope and aspect for the overlays.
    private func analyse() async {
        guard let r = region, !analysing else { return }
        // Keep the area small enough that a 90 m elevation model still says something useful per cell.
        guard r.span.latitudeDelta < 0.5 else { message = "Zoom in to read terrain"; return }
        analysing = true; message = nil
        defer { analysing = false }
        let b = Geo.Bounds(
            minLat: r.center.latitude - r.span.latitudeDelta / 2, minLon: r.center.longitude - r.span.longitudeDelta / 2,
            maxLat: r.center.latitude + r.span.latitudeDelta / 2, maxLon: r.center.longitude + r.span.longitudeDelta / 2)
        let n = 16
        do {
            let e = try await ElevationService.elevations(for: TerrainGrid.sampleCoords(bounds: b, rows: n, cols: n))
            let g = TerrainGrid(bounds: b, rows: n, cols: n, elevs: e)
            grid = g
            cells = g.cells()
            if overlay == .none { overlay = .steepness }
        } catch { message = error.localizedDescription }
    }

    private func refreshProfile() async {
        guard draft.count > 1 else { dense = []; denseElevs = []; return }
        let length = Geo.length(draft)
        let d = Geo.densify(draft, step: max(60, length / 60))
        fetchingProfile = true
        defer { fetchingProfile = false }
        if var e = try? await ElevationService.elevations(for: d), e.count == d.count {
            // The elevation model is coarser than the sampling, which shows up as stair-steps and false
            // steep legs. Two passes of a 1-2-1 blur recover the underlying slope.
            for _ in 0..<2 where e.count > 2 {
                var s = e
                for i in 1..<(e.count - 1) { s[i] = (e[i - 1] + 2 * e[i] + e[i + 1]) / 4 }
                e = s
            }
            dense = d; denseElevs = e; message = nil
        } else {
            message = "Could not fetch elevation"
        }
    }

    private func commitName() {
        let name = nameText.trimmingCharacters(in: .whitespaces)
        switch naming {
        case .pin:
            if let c = region?.center { model.library.pins.append(Pin(name: name.isEmpty ? "Pin" : name, coord: Coord(c))) }
        case .route:
            model.library.routes.append(SavedRoute(name: name.isEmpty ? "Route" : name, coords: dense.isEmpty ? draft : dense, elevs: dense.isEmpty ? [] : denseElevs))
            draft = []; dense = []; denseElevs = []; planning = false; message = nil
        case .area:
            if let grid { areas.append(SavedArea(name: name.isEmpty ? "Area" : name, grid: grid)); SavedArea.store(areas) }
        case nil: break
        }
        naming = nil
    }
}

/// Pins, routes and collections, with GPX and KML import.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var onShow: (Coord) -> Void
    @State private var importing = false
    @State private var message: String?
    @State private var newCollection = false
    @State private var collectionName = ""

    var body: some View {
        @Bindable var library = model.library
        NavigationStack {
            List {
                if library.pins.isEmpty, library.routes.isEmpty {
                    ContentUnavailableView("Nothing saved yet", systemImage: "books.vertical", description: Text("Drop pins, plan routes, or import GPX and KML files."))
                }
                ForEach(library.collections) { c in
                    Section(c.name) { items(collection: c.id) }
                }
                let loosePins = library.pins.filter { $0.collection == nil }, looseRoutes = library.routes.filter { $0.collection == nil }
                if !loosePins.isEmpty || !looseRoutes.isEmpty {
                    Section(library.collections.isEmpty ? "Saved" : "Not in a collection") { items(collection: nil) }
                }
                Section {
                    Button { importing = true } label: { Label("Import GPX or KML", systemImage: "square.and.arrow.down") }
                    Button { collectionName = ""; newCollection = true } label: { Label("New collection", systemImage: "folder.badge.plus") }
                } footer: {
                    Text((message.map { $0 + "\n" } ?? "") + "Your library is stored on this phone. Syncing it between devices would need iCloud, which is not set up.")
                }
            }
            .navigationTitle("Library").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: FileImport.fileTypes, allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                Task { message = await model.importFiles(urls).text }
            }
            .alert("New collection", isPresented: $newCollection) {
                TextField("Name", text: $collectionName)
                Button("Create") { if !collectionName.isEmpty { library.collections.append(PlaceCollection(name: collectionName, colorIndex: library.collections.count % 6)) } }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    @ViewBuilder
    private func items(collection: UUID?) -> some View {
        let u = model.units
        ForEach(model.library.routes.filter { $0.collection == collection }) { r in
            NavigationLink { RouteDetailView(routeID: r.id) } label: {
                HStack {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(Theme.dusk).frame(width: 26)
                    VStack(alignment: .leading) {
                        Text(r.name)
                        Text(r.elevs.isEmpty ? u.distanceText(Geo.length(r.coords)) : "\(u.distanceText(r.profile.distance)) · ↑\(u.heightText(r.profile.ascent)) ↓\(u.heightText(r.profile.descent))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .swipeActions { Button("Delete", role: .destructive) { model.library.routes.removeAll { $0.id == r.id } } }
            .contextMenu { moveMenu { id in if let i = model.library.routes.firstIndex(where: { $0.id == r.id }) { model.library.routes[i].collection = id } } }
        }
        ForEach(model.library.pins.filter { $0.collection == collection }) { p in
            Button { onShow(p.coord); dismiss() } label: {
                HStack {
                    Image(systemName: p.icon).foregroundStyle(Theme.accent).frame(width: 26)
                    VStack(alignment: .leading) {
                        Text(p.name).foregroundStyle(.primary)
                        Text(String(format: "%.4f, %.4f", p.coord.lat, p.coord.lon) + (p.alt.map { " · \(u.heightText($0))" } ?? "")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .swipeActions { Button("Delete", role: .destructive) { model.library.pins.removeAll { $0.id == p.id } } }
            .contextMenu { moveMenu { id in if let i = model.library.pins.firstIndex(where: { $0.id == p.id }) { model.library.pins[i].collection = id } } }
        }
    }

    @ViewBuilder
    private func moveMenu(_ move: @escaping (UUID?) -> Void) -> some View {
        ForEach(model.library.collections) { c in Button("Move to \(c.name)") { move(c.id) } }
        Button("Remove from collection") { move(nil) }
    }
}

struct RouteDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var routeID: UUID
    @State private var gpx: URL?

    var body: some View {
        let u = model.units
        ScrollView {
            if let r = model.library.routes.first(where: { $0.id == routeID }) {
                let p = r.profile
                VStack(alignment: .leading, spacing: 14) {
                    Text(r.name).font(.largeTitle.weight(.bold))
                    Map(initialPosition: TrackLines.region(for: Geo.bounds(r.coords), pad: 0.3).map { .region($0) } ?? .automatic) {
                        MapPolyline(coordinates: r.coords.map(\.cl)).stroke(Theme.dusk, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    }
                    .mapStyle(.hybrid(elevation: .realistic))
                    .frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        StatTile(label: "Distance", value: u.distance(r.elevs.isEmpty ? Geo.length(r.coords) : p.distance), unit: u.distanceUnit)
                        if !r.elevs.isEmpty {
                            StatTile(label: "Steepest", value: String(format: "%.0f°", p.maxGrade))
                            StatTile(label: "Climb", value: u.height(p.ascent), unit: u.heightUnit)
                            StatTile(label: "Descent", value: u.height(p.descent), unit: u.heightUnit)
                        }
                    }
                    if !r.elevs.isEmpty {
                        Card {
                            Chart(Array(r.coords.indices), id: \.self) { i in
                                LineMark(x: .value("Distance", u.distanceValue(p.cumulative[i])), y: .value("Elevation", u.heightValue(r.elevs[i]))).foregroundStyle(Theme.dusk)
                            }
                            .chartYScale(domain: u.heightValue((r.elevs.min() ?? 0) - 10)...u.heightValue((r.elevs.max() ?? 1) + 10))
                            .frame(height: 140)
                        }
                    }
                    if let gpx {
                        ShareLink(item: gpx) { Label("Send GPX", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity).padding(.vertical, 12) }.buttonStyle(.bordered)
                    } else {
                        Button {
                            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(r.name.replacingOccurrences(of: "/", with: "-")).gpx")
                            if (try? GPX.exportRoute(name: r.name, coords: r.coords, elevs: r.elevs).write(to: url, atomically: true, encoding: .utf8)) != nil { gpx = url }
                        } label: { Label("Export GPX", systemImage: "doc.badge.arrow.up").frame(maxWidth: .infinity).padding(.vertical, 12) }.buttonStyle(.bordered)
                    }
                    Button(role: .destructive) { model.library.routes.removeAll { $0.id == routeID }; dismiss() } label: { Label("Delete route", systemImage: "trash").frame(maxWidth: .infinity) }
                }
                .padding(16)
            }
        }
        .background(Theme.page)
        .navigationBarTitleDisplayMode(.inline)
    }
}
