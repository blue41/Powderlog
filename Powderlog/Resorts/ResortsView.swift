import MapKit
import SwiftUI

struct ResortsView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var finding = false

    private var visited: [String: Int] {
        Dictionary(grouping: model.log.recordings.compactMap(\.resortID)) { $0 }.mapValues(\.count)
    }

    private var filtered: [Resort] {
        let all = model.resorts.resorts.sorted { $0.name < $1.name }
        guard !query.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.place.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                let mine = filtered.filter { visited[$0.id] != nil || model.resorts.downloaded.contains($0.id) }
                if !mine.isEmpty {
                    Section("Yours") { ForEach(mine) { row($0) } }
                }
                Section {
                    ForEach(filtered.filter { r in !mine.contains(r) }) { row($0) }
                } header: { Text("All resorts") } footer: {
                    Text("Trail maps are built from OpenStreetMap when you open a resort. If yours is not listed, find it on the map.")
                }
                Section {
                    Button { finding = true } label: { Label("Find a ski area on the map", systemImage: "magnifyingglass") }
                }
            }
            .searchable(text: $query, prompt: "Resort or region")
            .navigationTitle("Resorts")
            .navigationDestination(for: Resort.self) { ResortDetailView(resort: $0) }
            .sheet(isPresented: $finding) { FindResortView() }
        }
    }

    private func row(_ r: Resort) -> some View {
        NavigationLink(value: r) {
            HStack(spacing: 12) {
                Image(systemName: "mountain.2.fill").foregroundStyle(Theme.ice).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.name).font(.body.weight(.semibold))
                    Text(r.place).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let n = visited[r.id] { Text("\(n) day\(n == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary) }
                if model.resorts.downloaded.contains(r.id) { Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.pine).accessibilityLabel("Saved offline") }
            }
        }
    }
}

/// Lets the rider point at any spot on the map and look up ski areas mapped nearby.
struct FindResortView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition = .region(MKCoordinateRegion(center: .init(latitude: 46.8, longitude: 9.8), span: .init(latitudeDelta: 3, longitudeDelta: 3)))
    @State private var center = Coord(lat: 46.8, lon: 9.8)
    @State private var results: [Resort] = []
    @State private var searching = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Map(position: $camera) {
                    ForEach(results) { r in Marker(r.name, systemImage: "mountain.2.fill", coordinate: r.coord.cl).tint(Theme.accent) }
                }
                .onMapCameraChange(frequency: .onEnd) { ctx in center = Coord(ctx.region.center) }
                .overlay { Image(systemName: "plus").font(.title3.weight(.light)).foregroundStyle(.secondary).allowsHitTesting(false) }
                .frame(height: 300)
                List {
                    Section {
                        Button {
                            searching = true; message = nil
                            Task {
                                do {
                                    results = try await model.resorts.search(near: center)
                                    if results.isEmpty { message = "No named ski areas are mapped within 60 km of the crosshair." }
                                } catch { message = error.localizedDescription }
                                searching = false
                            }
                        } label: { HStack { Label("Search around the crosshair", systemImage: "scope"); if searching { Spacer(); ProgressView() } } }
                            .disabled(searching)
                        if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                    }
                    Section(results.isEmpty ? "" : "Found") {
                        ForEach(results) { r in
                            let added = model.resorts.resort(r.id) != nil
                            Button {
                                model.resorts.addCustom(r)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(r.name).foregroundStyle(.primary)
                                        Text(String(format: "%.0f km from crosshair", Geo.distance(center, r.coord) / 1000)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: added ? "checkmark.circle.fill" : "plus.circle").foregroundStyle(added ? Theme.pine : Theme.accent)
                                }
                            }
                            .disabled(added)
                        }
                    }
                }
            }
            .navigationTitle("Find a ski area").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct ResortDetailView: View {
    @Environment(AppModel.self) private var model
    var resort: Resort

    @State private var map: ResortMap?
    @State private var loading = false
    @State private var error: String?
    @State private var forecast: Forecast?
    @State private var statuses: [String: LiftState] = [:]
    @State private var reporting = false
    @State private var patrol = ""
    @State private var addingElevation = false

    private var u: Units { model.units }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(resort.name).font(.largeTitle.weight(.bold)).lineLimit(2).minimumScaleFactor(0.7)
                    Text(resort.place).font(.subheadline).foregroundStyle(.secondary)
                }
                if let map { overview(map) } else if loading {
                    Card { HStack(spacing: 10) { ProgressView(); Text("Building the trail map…").foregroundStyle(.secondary) } }
                } else if let error {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Could not load the trail map", systemImage: "wifi.exclamationmark").font(.subheadline.weight(.semibold))
                            Text(error).font(.footnote).foregroundStyle(.secondary)
                            Button("Try again") { Task { await load(refresh: true) } }.buttonStyle(.bordered)
                        }
                    }
                }
                weather
                if let map, !map.lifts.isEmpty { lifts(map) }
                conditions
                if let map, !map.trails.isEmpty { trails(map) }
                safety
                if let map { Text(map.attribution).font(.caption2).foregroundStyle(.tertiary) }
            }
            .padding(16)
        }
        .background(Theme.page)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load(refresh: false) }
        .sheet(isPresented: $reporting) { ReportConditionsView(resort: resort) }
    }

    private func load(refresh: Bool) async {
        patrol = model.resorts.patrolNumbers[resort.id] ?? ""
        loading = true; error = nil
        // Weather does not depend on the trail map: it is fetched alongside and shown the moment it arrives,
        // however long the map takes.
        async let weather: Void = loadWeather()
        let persist = model.entitlements.has(.offlineMaps) || model.resorts.downloaded.contains(resort.id)
        do {
            let m = try await model.resorts.map(for: resort, refresh: refresh, persist: persist)
            map = m
            if model.entitlements.has(.liveStatus) { statuses = await model.liftStatus.status(for: m.lifts) }
        } catch { self.error = error.localizedDescription }
        loading = false
        // Elevation arrives second: the map is usable without it, and vertical and pitch fill in when it lands.
        if let m = map, !m.hasElevation, !m.trails.isEmpty {
            addingElevation = true
            if let better = await model.resorts.addElevation(to: resort, persist: persist) { map = better }
            addingElevation = false
        }
        await weather
    }

    private func loadWeather() async {
        guard forecast == nil, let f = try? await WeatherService.forecast(at: resort.coord, elevation: nil) else { return }
        forecast = f
    }

    @ViewBuilder
    private func overview(_ map: ResortMap) -> some View {
        let s = map.summary
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            StatTile(label: "Trails", value: "\(s.trailCount)", icon: "figure.skiing.downhill")
            StatTile(label: "Lifts", value: "\(s.liftCount)", icon: "cablecar")
            StatTile(label: "Trail length", value: u.distance(s.totalLength), unit: u.distanceUnit)
            if let top = map.summit, let base = map.base {
                StatTile(label: "Summit", value: u.height(top), unit: u.heightUnit, icon: "mountain.2")
                StatTile(label: "Base", value: u.height(base), unit: u.heightUnit)
                StatTile(label: "Vertical", value: u.height(top - base), unit: u.heightUnit, tint: Theme.accent)
            }
        }
        if addingElevation {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Measuring summit, base and vertical…").font(.caption).foregroundStyle(.secondary) }
        }
        if s.trailCount > 0 {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Terrain mix").font(.headline)
                    let groups: [(String, [Difficulty])] = [("Easy", [.novice, .easy]), ("Intermediate", [.intermediate]), ("Advanced", [.advanced]), ("Expert", [.expert, .freeride])]
                    let counts = groups.map { g in g.1.reduce(0) { $0 + (s.byDifficulty[$1] ?? 0) } }
                    let total = max(1, counts.reduce(0, +))
                    GeometryReader { geo in
                        HStack(spacing: 2) {
                            ForEach(0..<4, id: \.self) { i in
                                if counts[i] > 0 { Theme.color(groups[i].1[0]).frame(width: max(4, (geo.size.width - 6) * CGFloat(counts[i]) / CGFloat(total))) }
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 12)
                    HStack {
                        ForEach(0..<4, id: \.self) { i in
                            HStack(spacing: 4) {
                                DifficultyBadge(difficulty: groups[i].1[0], size: 9)
                                Text("\(groups[i].0) \(counts[i])").font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            if i < 3 { Spacer(minLength: 2) }
                        }
                    }
                }
            }
        }
        HStack(spacing: 10) {
            NavigationLink { TrailMapView(resort: resort, map: map, threeD: false) } label: {
                Label("Trail map", systemImage: "map.fill").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13).background(Theme.glow, in: Capsule()).foregroundStyle(.white)
            }
            .accessibilityIdentifier("openTrailMap")
            if model.entitlements.has(.replay3D) {
                NavigationLink { TrailMapView(resort: resort, map: map, threeD: true) } label: { threeDLabel }
            } else {
                Button { model.paywall = .replay3D } label: { threeDLabel }
            }
        }
        offline
    }

    private var threeDLabel: some View {
        HStack(spacing: 6) { Image(systemName: "rotate.3d"); Text("3D map"); if !model.entitlements.has(.replay3D) { PremiumBadge(tier: .plus) } }
            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13).background(Theme.card, in: Capsule()).foregroundStyle(.primary)
    }

    private var offline: some View {
        let saved = model.resorts.downloaded.contains(resort.id)
        return Card {
            HStack(spacing: 12) {
                Image(systemName: saved ? "arrow.down.circle.fill" : "arrow.down.circle").font(.title2).foregroundStyle(saved ? Theme.pine : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) { Text(saved ? "Saved for offline" : "Keep this map offline").font(.subheadline.weight(.semibold)); if !saved { PremiumBadge(tier: .plus) } }
                    Text("Trails, lifts and elevations are stored on the phone. The background map itself still needs a connection.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if saved {
                    Button("Remove") { model.resorts.removeDownload(resort.id) }.font(.caption.weight(.semibold))
                } else {
                    Button("Save") { model.gate(.offlineMaps) { model.resorts.keepOffline(resort.id) } }.buttonStyle(.bordered)
                }
            }
        }
    }

    @ViewBuilder
    private var weather: some View {
        if let f = forecast {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: Forecast.symbol(f.code)).font(.system(size: 34)).foregroundStyle(Forecast.tint(f.code))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(u.temperature(f.temperature)).font(.system(size: 34, weight: .bold, design: .rounded))
                            Text(Forecast.text(f.code)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Label(u.system == .metric ? String(format: "%.0f km/h", f.wind) : String(format: "%.0f mph", f.wind / 1.609), systemImage: "wind").font(.caption)
                            if let d = f.snowDepth, d > 0 { Label("\(u.snow(d * 100)) base", systemImage: "snowflake").font(.caption) }
                        }
                        .foregroundStyle(.secondary)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(f.days) { d in
                                VStack(spacing: 5) {
                                    Text(d.date.formatted(.dateTime.weekday(.abbreviated))).font(.caption.weight(.semibold))
                                    Image(systemName: Forecast.symbol(d.code)).foregroundStyle(Forecast.tint(d.code)).frame(height: 22)
                                    Text("\(u.temperature(d.high)) / \(u.temperature(d.low))").font(.caption2).foregroundStyle(.secondary)
                                    Text(d.snowfall > 0 ? u.snow(d.snowfall) : "–").font(.caption2.weight(.bold)).foregroundStyle(d.snowfall > 0 ? Theme.ice : .secondary)
                                }
                                .frame(minWidth: 52)
                            }
                        }
                    }
                    Text("Forecast for mid-mountain from Open-Meteo. Bottom row is expected snowfall.").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func lifts(_ map: ResortMap) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { SectionTitle("Lifts"); if !model.entitlements.has(.liveStatus) { PremiumBadge(tier: .plus) } }
            if model.entitlements.has(.liveStatus) {
                Text(model.liftStatus.isSimulated ? "Status shown here is simulated. No open live-status feed exists, so real status needs a data agreement with each resort." : "Live status")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Button { model.paywall = .liveStatus } label: { Text("See which lifts are running").font(.caption.weight(.semibold)) }
            }
            VStack(spacing: 0) {
                ForEach(map.lifts.sorted { $0.vertical > $1.vertical }) { l in
                    HStack(spacing: 10) {
                        Image(systemName: "cablecar").foregroundStyle(.secondary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(l.name).font(.subheadline.weight(.semibold))
                            Text([l.kindLabel, l.vertical > 0 ? "\(u.heightText(l.vertical)) rise" : nil, u.distanceText(l.length)].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let st = statuses[l.id] {
                            Text(st.label).font(.caption.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 3)
                                .background((st == .open ? Theme.pine : st == .hold ? Color.orange : Color.red).opacity(0.18), in: Capsule())
                                .foregroundStyle(st == .open ? Theme.pine : st == .hold ? Color.orange : Color.red)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    Divider().padding(.leading, 46)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var conditions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("Conditions")
                Button { reporting = true } label: { Label("Report", systemImage: "plus.bubble") }.font(.subheadline.weight(.semibold))
            }
            ForEach(model.resorts.reports(for: resort.id).prefix(5)) { r in
                Card(padding: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(r.author).font(.subheadline.weight(.semibold))
                            if r.isSample { Text("SAMPLE").font(.system(size: 8, weight: .heavy)).padding(.horizontal, 4).padding(.vertical, 1.5).background(Color.secondary.opacity(0.18), in: Capsule()).foregroundStyle(.secondary) }
                            Spacer()
                            Text(r.date.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            Label(r.surface, systemImage: "snowflake")
                            Label(r.crowd, systemImage: "person.3")
                            HStack(spacing: 1) { ForEach(0..<5, id: \.self) { Image(systemName: $0 < r.rating ? "star.fill" : "star").font(.system(size: 9)) } }.foregroundStyle(.yellow)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        if !r.note.isEmpty { Text(r.note).font(.subheadline) }
                    }
                }
            }
            Text("Reports marked sample are placeholders. Sharing reports between riders needs a server; yours are stored on this phone.").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private func trails(_ map: ResortMap) -> some View {
        // One row per named trail: OSM often splits a trail into several ways.
        var merged: [String: (Trail, Double, Double)] = [:]
        for t in map.trails where !t.name.isEmpty {
            if let m = merged[t.name] { merged[t.name] = (m.0, m.1 + t.length, m.2 + t.vertical) } else { merged[t.name] = (t, t.length, t.vertical) }
        }
        let rows = merged.values.sorted { ($0.0.difficulty, $0.0.name) < ($1.0.difficulty, $1.0.name) }
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Trails", trailing: "\(rows.count) named")
            VStack(spacing: 0) {
                ForEach(rows, id: \.0.id) { t, length, vertical in
                    HStack(spacing: 10) {
                        DifficultyBadge(difficulty: t.difficulty, size: 12).frame(width: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.name).font(.subheadline.weight(.semibold))
                            Text([t.difficulty.label, t.groomed == true ? "groomed" : nil].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(u.distanceText(length)).font(.caption.weight(.semibold)).monospacedDigit()
                            if vertical > 0 { Text("\(u.heightText(vertical)) · \(String(format: "%.0f°", atan2(vertical, max(1, length)) * 180 / .pi))").font(.caption2).foregroundStyle(.secondary).monospacedDigit() }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    Divider().padding(.leading, 46)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var safety: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Safety")
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    if let url = URL(string: "tel:\(resort.emergencyNumber)") {
                        Link(destination: url) {
                            Label("Emergency services: \(resort.emergencyNumber)", systemImage: "phone.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.red)
                        }
                    }
                    Divider()
                    Text("Ski patrol").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    HStack {
                        TextField("Add this resort's patrol number", text: $patrol).keyboardType(.phonePad)
                            .onChange(of: patrol) { _, v in model.resorts.patrolNumbers[resort.id] = v.isEmpty ? nil : v }
                        if !patrol.isEmpty, let url = URL(string: "tel:\(patrol.filter { $0.isNumber || $0 == "+" })") {
                            Link(destination: url) { Image(systemName: "phone.circle.fill").font(.title2) }
                        }
                    }
                    Text("Patrol numbers are not bundled because they change and a wrong one is worse than none. It is printed on the trail map and your lift ticket; save it here before you head up.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ReportConditionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var resort: Resort
    @State private var surface = ConditionReport.surfaces[1]
    @State private var crowd = ConditionReport.crowds[1]
    @State private var rating = 4
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Picker("Snow", selection: $surface) { ForEach(ConditionReport.surfaces, id: \.self) { Text($0) } }
                Picker("Crowds", selection: $crowd) { ForEach(ConditionReport.crowds, id: \.self) { Text($0) } }
                Stepper("Rating: \(rating) of 5", value: $rating, in: 1...5)
                Section("Notes") { TextField("What should others know?", text: $note, axis: .vertical).lineLimit(3...6) }
            }
            .navigationTitle(resort.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Post") {
                        model.resorts.add(ConditionReport(resortID: resort.id, author: model.settings.name, surface: surface, crowd: crowd, note: note, rating: rating))
                        dismiss()
                    }
                }
            }
        }
    }
}
