import Foundation
import Observation

enum Disk {
    static var root: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Powderlog", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    static func dir(_ name: String) -> URL {
        let d = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func read<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func write<T: Encodable>(_ value: T, _ url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Preferences, persisted in UserDefaults.
@Observable
final class Settings {
    private let d = UserDefaults.standard

    var units: UnitSystem { didSet { d.set(units.rawValue, forKey: "units") } }
    var sport: Sport { didSet { d.set(sport.rawValue, forKey: "sport") } }
    var weightKg: Double { didSet { d.set(weightKg, forKey: "weightKg") } }
    var name: String { didSet { d.set(name, forKey: "name") } }
    /// When on, recording plays back a simulated day instead of using GPS.
    var demoMode: Bool { didSet { d.set(demoMode, forKey: "demoMode") } }
    /// Save each finished day to Apple Health without being asked.
    var saveToHealth: Bool { didSet { d.set(saveToHealth, forKey: "saveToHealth") } }
    /// The rider has been through the Health permission sheet at least once.
    var healthConnected: Bool { didSet { d.set(healthConnected, forKey: "healthConnected") } }
    /// Bring heart rate and measured energy in from Health.
    var readHealthVitals: Bool { didSet { d.set(readHealthVitals, forKey: "readHealthVitals") } }
    /// Use weight, age and sex from Health instead of the values typed in here.
    var useHealthProfile: Bool { didSet { d.set(useHealthProfile, forKey: "useHealthProfile") } }
    /// Turn ski and snowboard workouts that a watch or another app recorded into days.
    var importHealthWorkouts: Bool { didSet { d.set(importHealthWorkouts, forKey: "importHealthWorkouts") } }
    var lastHealthImport: Date? { didSet { d.set(lastHealthImport, forKey: "lastHealthImport") } }
    /// Workouts in Health whose imported day the rider deleted, so importing does not bring them back.
    var dismissedHealthWorkouts: Set<String> { didSet { d.set(Array(dismissedHealthWorkouts), forKey: "dismissedHealthWorkouts") } }
    /// The last profile read from Health, kept so it is there at launch.
    var healthProfile: HealthProfile? { didSet { d.set(healthProfile.flatMap { try? JSONEncoder().encode($0) }, forKey: "healthProfile") } }
    /// 0 means not set.
    var manualAge: Int { didSet { d.set(manualAge, forKey: "manualAge") } }
    var manualSex: BodyProfile.Sex? { didSet { d.set(manualSex?.rawValue, forKey: "manualSex") } }
    /// 0 means work it out from age.
    var maxHROverride: Int { didSet { d.set(maxHROverride, forKey: "maxHROverride") } }
    var shareLocation: Bool { didSet { d.set(shareLocation, forKey: "shareLocation") } }
    var onboarded: Bool { didSet { d.set(onboarded, forKey: "onboarded") } }

    var u: Units { Units(system: units) }

    /// The rider as the energy and heart-rate maths should see them: Health's values where shared, typed-in ones otherwise.
    var profile: BodyProfile {
        let h = useHealthProfile ? healthProfile : nil
        return BodyProfile(
            weightKg: h?.weightKg ?? weightKg, age: h?.age ?? (manualAge > 0 ? manualAge : nil), sex: h?.sex ?? manualSex, restingHR: h?.restingHR,
            measuredMaxHR: maxHROverride > 0 ? Double(maxHROverride) : nil)
    }

    init() {
        let metricLocale = Locale.current.measurementSystem != .us
        units = UnitSystem(rawValue: d.string(forKey: "units") ?? "") ?? (metricLocale ? .metric : .imperial)
        sport = Sport(rawValue: d.string(forKey: "sport") ?? "") ?? .ski
        weightKg = d.object(forKey: "weightKg") as? Double ?? 75
        name = d.string(forKey: "name") ?? "You"
        #if targetEnvironment(simulator)
            let demoDefault = true
        #else
            let demoDefault = false
        #endif
        demoMode = d.object(forKey: "demoMode") != nil ? d.bool(forKey: "demoMode") : demoDefault
        saveToHealth = d.bool(forKey: "saveToHealth")
        healthConnected = d.bool(forKey: "healthConnected")
        readHealthVitals = d.object(forKey: "readHealthVitals") != nil ? d.bool(forKey: "readHealthVitals") : true
        useHealthProfile = d.object(forKey: "useHealthProfile") != nil ? d.bool(forKey: "useHealthProfile") : true
        importHealthWorkouts = d.bool(forKey: "importHealthWorkouts")
        lastHealthImport = d.object(forKey: "lastHealthImport") as? Date
        dismissedHealthWorkouts = Set(d.stringArray(forKey: "dismissedHealthWorkouts") ?? [])
        healthProfile = d.data(forKey: "healthProfile").flatMap { try? JSONDecoder().decode(HealthProfile.self, from: $0) }
        manualAge = d.integer(forKey: "manualAge")
        manualSex = d.string(forKey: "manualSex").flatMap(BodyProfile.Sex.init(rawValue:))
        maxHROverride = d.integer(forKey: "maxHROverride")
        shareLocation = d.bool(forKey: "shareLocation")
        onboarded = d.bool(forKey: "onboarded")
    }
}

/// Every recorded, imported or sample day. Summaries live in one index file; points are one file per day.
@Observable
final class LogStore {
    private(set) var recordings: [Recording] = []
    @ObservationIgnored private var cache: [UUID: [TrackPoint]] = [:]
    @ObservationIgnored private var cacheOrder: [UUID] = []

    private var indexURL: URL { Disk.root.appendingPathComponent("index.json") }
    private func trackURL(_ id: UUID) -> URL { Disk.dir("tracks").appendingPathComponent("\(id.uuidString).track") }

    init() {
        recordings = (Disk.read([Recording].self, indexURL) ?? []).sorted { $0.start > $1.start }
    }

    var seasons: [Season] { Array(Set(recordings.map { Season(containing: $0.start) })).sorted(by: >) }
    func recordings(in season: Season) -> [Recording] { recordings.filter { Season(containing: $0.start) == season } }

    func points(for id: UUID) -> [TrackPoint] {
        if let c = cache[id] { return c }
        let pts = (try? Data(contentsOf: trackURL(id))).map(TrackCodec.decode) ?? []
        cache[id] = pts
        cacheOrder.append(id)
        if cacheOrder.count > 6 { cache[cacheOrder.removeFirst()] = nil }
        return pts
    }

    func add(_ r: Recording, points: [TrackPoint]) {
        try? TrackCodec.encode(points).write(to: trackURL(r.id), options: .atomic)
        cache[r.id] = points
        cacheOrder.append(r.id)
        recordings.removeAll { $0.id == r.id }
        recordings.append(r)
        recordings.sort { $0.start > $1.start }
        save()
    }

    func update(_ r: Recording) {
        guard let i = recordings.firstIndex(where: { $0.id == r.id }) else { return }
        recordings[i] = r
        save()
    }

    func delete(_ id: UUID) {
        recordings.removeAll { $0.id == id }
        cache[id] = nil
        try? FileManager.default.removeItem(at: trackURL(id))
        save()
    }

    /// Stores a day whose points changed too, e.g. after heart rate was merged in.
    func replace(_ r: Recording, points: [TrackPoint]) { add(r, points: points) }

    func deleteAll(source: String? = nil) {
        for r in recordings where source == nil || r.source == source { try? FileManager.default.removeItem(at: trackURL(r.id)) }
        recordings.removeAll { source == nil || $0.source == source }
        cache = [:]; cacheOrder = []
        save()
    }

    @ObservationIgnored private var saveScheduled = false

    /// Writes the index once the current burst of changes is over. Importing a season changes dozens of days in
    /// quick succession, and rewriting the whole index for each would stall the screen.
    private func save() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.async { [self] in
            saveScheduled = false
            Disk.write(recordings, indexURL)
        }
    }
}

// MARK: Library

struct Pin: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var coord: Coord
    var alt: Double?
    var note: String = ""
    var icon: String = "mappin"
    var collection: UUID?
    var created = Date()
}

struct SavedRoute: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var coords: [Coord]
    var elevs: [Double] = []
    var note: String = ""
    var collection: UUID?
    var created = Date()

    var profile: RouteProfile { RouteProfile(coords: coords, elevs: elevs) }
}

struct PlaceCollection: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var colorIndex: Int = 0
}

/// Pins, planned routes and the collections that organise them.
@Observable
final class LibraryStore {
    private struct File: Codable {
        var pins: [Pin] = []
        var routes: [SavedRoute] = []
        var collections: [PlaceCollection] = []
    }

    var pins: [Pin] = [] { didSet { save() } }
    var routes: [SavedRoute] = [] { didSet { save() } }
    var collections: [PlaceCollection] = [] { didSet { save() } }
    @ObservationIgnored private var loading = true

    private var url: URL { Disk.root.appendingPathComponent("library.json") }

    init() {
        if let f = Disk.read(File.self, url) { pins = f.pins; routes = f.routes; collections = f.collections }
        loading = false
    }

    private func save() {
        guard !loading else { return }
        Disk.write(File(pins: pins, routes: routes, collections: collections), url)
    }

    /// Adds whatever a GPX or KML file held that is not a timed track, skipping items already saved.
    @discardableResult
    func add(_ file: ImportedFile, collectionName: String?) -> (routes: Int, pins: Int) {
        let newRoutes = file.routes.filter { r in !routes.contains { $0.name == r.name && $0.coords.count == r.coords.count && $0.coords.first == r.coords.first } }
        let newPins = file.waypoints.filter { w in !pins.contains { $0.name == w.name && $0.coord == w.coord } }
        var collection: UUID?
        if newRoutes.count + newPins.count > 1, let name = collectionName {
            let c = collections.first { $0.name == name } ?? PlaceCollection(name: name, colorIndex: collections.count % 6)
            if !collections.contains(c) { collections.append(c) }
            collection = c.id
        }
        for r in newRoutes { routes.append(SavedRoute(name: r.name, coords: r.coords, elevs: r.elevs, collection: collection)) }
        for w in newPins { pins.append(Pin(name: w.name, coord: w.coord, alt: w.alt, collection: collection)) }
        return (newRoutes.count, newPins.count)
    }
}

// MARK: Premium

enum Tier: Int, Codable, Comparable, CaseIterable {
    case free, plus, explore
    static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .free: "Free"
        case .plus: "Plus"
        case .explore: "Peak"
        }
    }
}

enum Feature: String, CaseIterable, Identifiable {
    case replay3D, race, offlineMaps, liveStatus, terrainOverlays, heatmap, routePlanner, customOffline
    var id: String { rawValue }

    var tier: Tier {
        switch self {
        case .replay3D, .race, .offlineMaps, .liveStatus: .plus
        case .terrainOverlays, .heatmap, .routePlanner, .customOffline: .explore
        }
    }

    var title: String {
        switch self {
        case .replay3D: "3D maps and replays"
        case .race: "Race your laps"
        case .offlineMaps: "Offline resort maps"
        case .liveStatus: "Live lift and run status"
        case .terrainOverlays: "Terrain overlays"
        case .heatmap: "Personal heatmap"
        case .routePlanner: "Route planner"
        case .customOffline: "Custom offline areas"
        }
    }

    var blurb: String {
        switch self {
        case .replay3D: "Fly through your day over real terrain."
        case .race: "Line up two runs and see where you gained time."
        case .offlineMaps: "Keep trail maps on your phone for when there is no signal."
        case .liveStatus: "See which lifts are turning before you commit."
        case .terrainOverlays: "Slope angle, snow preservation and first light."
        case .heatmap: "Everywhere you have ridden, on one map."
        case .routePlanner: "Draw a line and see its grade before you go."
        case .customOffline: "Save terrain data for any area, backcountry included."
        }
    }

    var icon: String {
        switch self {
        case .replay3D: "view.3d"
        case .race: "flag.checkered.2.crossed"
        case .offlineMaps: "arrow.down.circle"
        case .liveStatus: "dot.radiowaves.left.and.right"
        case .terrainOverlays: "square.3.layers.3d"
        case .heatmap: "flame"
        case .routePlanner: "point.topleft.down.to.point.bottomright.curvepath"
        case .customOffline: "map"
        }
    }
}
