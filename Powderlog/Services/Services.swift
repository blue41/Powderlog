import Foundation
import Observation
import os
import SwiftUI

enum Net {
    struct Failure: LocalizedError {
        var status: Int
        var errorDescription: String? { [429, 502, 503, 504].contains(status) ? "The data service is busy. Try again in a minute." : "The data service returned an error (\(status))." }
    }

    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        // Trail queries for the largest resorts take over half a minute on the public server.
        c.timeoutIntervalForRequest = 90
        c.httpAdditionalHeaders = ["User-Agent": "ski-tracker-app/1.0"]
        return URLSession(configuration: c)
    }()

    static func get(_ url: URL) async throws -> Data {
        let (data, resp) = try await session.data(from: url)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw Failure(status: h.statusCode) }
        return data
    }

    static func post(_ url: URL, form: [String: String]) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        req.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").data(using: .utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await session.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw Failure(status: h.statusCode) }
        return data
    }
}

/// The public OpenStreetMap query service. It is shared and occasionally busy, so brief failures are retried.
enum Overpass {
    static let log = Logger(subsystem: "dev.powderlog.ios", category: "overpass")

    static func run(_ query: String) async throws -> Data {
        let url = URL(string: "https://overpass-api.de/api/interpreter")!
        log.notice("query started")
        var attempt = 0
        while true {
            do {
                return try await Net.post(url, form: ["data": query])
            } catch let e as Net.Failure where [429, 502, 503, 504].contains(e.status) && attempt < 3 {
                attempt += 1
                try await Task.sleep(for: .seconds(Double(attempt) * 3))
            }
        }
    }
}

/// Ground elevation lookups from Open-Meteo (Copernicus DEM, about 90 m resolution).
/// The free tier is rate limited to roughly 600 points a minute and is for non-commercial use.
enum ElevationService {
    private struct Response: Decodable { var elevation: [Double] }

    static func elevations(for coords: [Coord]) async throws -> [Double] {
        var out: [Double] = []
        for start in stride(from: 0, to: coords.count, by: 100) {
            let chunk = Array(coords[start..<min(coords.count, start + 100)])
            let lat = chunk.map { String(format: "%.5f", $0.lat) }.joined(separator: ",")
            let lon = chunk.map { String(format: "%.5f", $0.lon) }.joined(separator: ",")
            let url = URL(string: "https://api.open-meteo.com/v1/elevation?latitude=\(lat)&longitude=\(lon)")!
            var attempt = 0
            while true {
                do {
                    let r = try JSONDecoder().decode(Response.self, from: try await Net.get(url))
                    guard r.elevation.count == chunk.count else { throw Net.Failure(status: 500) }
                    out += r.elevation
                    break
                } catch let e as Net.Failure where e.status == 429 && attempt < 3 {
                    attempt += 1
                    try await Task.sleep(for: .seconds(Double(attempt) * 20))
                }
            }
            if start + 100 < coords.count { try await Task.sleep(for: .milliseconds(600)) }
        }
        return out
    }
}

struct Resort: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var region: String
    var country: String
    var lat: Double
    var lon: Double
    /// Metres around the centre to search for trails and lifts.
    var radius: Int

    var coord: Coord { Coord(lat: lat, lon: lon) }
    var place: String { region.isEmpty ? country : "\(region), \(country)" }

    /// The general emergency number for the resort's country. Resort patrol numbers are not bundled.
    var emergencyNumber: String {
        switch country {
        case "US", "CA": "911"
        case "JP": "119"
        case "NZ": "111"
        case "AU": "000"
        case "CL": "131"
        default: "112"
        }
    }
}

struct ConditionReport: Codable, Hashable, Identifiable {
    var id = UUID()
    var resortID: String
    var date = Date()
    var author: String
    var surface: String
    var crowd: String
    var note: String
    var rating: Int
    /// True for reports that came from the built-in demo feed rather than this device.
    var isSample = false

    static let surfaces = ["Powder", "Packed powder", "Groomed", "Hardpack", "Icy", "Slush", "Variable"]
    static let crowds = ["Empty", "Quiet", "Busy", "Packed"]
}

struct Forecast: Hashable {
    struct Day: Hashable, Identifiable {
        var id: Date { date }
        var date: Date
        var code: Int
        var high: Double
        var low: Double
        var snowfall: Double
        var wind: Double
    }

    var temperature: Double
    var code: Int
    var wind: Double
    var snowDepth: Double?
    var days: [Day]

    static func symbol(_ code: Int) -> String {
        switch code {
        case 0: "sun.max.fill"
        case 1, 2: "cloud.sun.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51...67: "cloud.rain.fill"
        case 71...77, 85, 86: "cloud.snow.fill"
        case 80...82: "cloud.heavyrain.fill"
        case 95...99: "cloud.bolt.fill"
        default: "cloud.fill"
        }
    }

    /// A colour that reads on both light and dark cards, unlike the system's white multicolour clouds.
    static func tint(_ code: Int) -> Color {
        switch code {
        case 0: .yellow
        case 1, 2: .orange
        case 51...67, 80...82: .blue
        case 71...77, 85, 86: Color(red: 0.33, green: 0.72, blue: 0.95)
        case 95...99: .purple
        default: .gray
        }
    }

    static func text(_ code: Int) -> String {
        switch code {
        case 0: "Clear"
        case 1, 2: "Partly cloudy"
        case 3: "Overcast"
        case 45, 48: "Fog"
        case 51...57: "Drizzle"
        case 61...67: "Rain"
        case 71...77: "Snow"
        case 80...82: "Showers"
        case 85, 86: "Snow showers"
        case 95...99: "Thunderstorm"
        default: "Cloudy"
        }
    }
}

enum WeatherService {
    private struct Response: Decodable {
        struct Current: Decodable { var temperature_2m: Double; var weather_code: Int; var wind_speed_10m: Double; var snow_depth: Double? }
        struct Daily: Decodable {
            var time: [String]
            var weather_code: [Int]
            var temperature_2m_max: [Double]
            var temperature_2m_min: [Double]
            var snowfall_sum: [Double]
            var wind_speed_10m_max: [Double]
        }
        var current: Current
        var daily: Daily
    }

    static func forecast(at c: Coord, elevation: Double?) async throws -> Forecast {
        var s = "https://api.open-meteo.com/v1/forecast?latitude=\(String(format: "%.4f", c.lat))&longitude=\(String(format: "%.4f", c.lon))"
        if let elevation { s += "&elevation=\(Int(elevation))" }
        s += "&current=temperature_2m,weather_code,wind_speed_10m,snow_depth"
        s += "&daily=weather_code,temperature_2m_max,temperature_2m_min,snowfall_sum,wind_speed_10m_max&timezone=auto&forecast_days=7"
        let r = try JSONDecoder().decode(Response.self, from: try await Net.get(URL(string: s)!))
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        let days = r.daily.time.indices.compactMap { i -> Forecast.Day? in
            guard let d = f.date(from: r.daily.time[i]) else { return nil }
            return Forecast.Day(
                date: d, code: r.daily.weather_code[i], high: r.daily.temperature_2m_max[i], low: r.daily.temperature_2m_min[i],
                snowfall: r.daily.snowfall_sum[i], wind: r.daily.wind_speed_10m_max[i])
        }
        return Forecast(temperature: r.current.temperature_2m, code: r.current.weather_code, wind: r.current.wind_speed_10m, snowDepth: r.current.snow_depth, days: days)
    }
}

struct NothingMapped: LocalizedError {
    var km: Int
    var errorDescription: String? { "No ski trails or lifts are mapped in OpenStreetMap within \(km) km of this resort's centre." }
}

/// The resort catalogue, trail maps (downloaded from OpenStreetMap and cached), and condition reports.
@Observable
final class ResortStore {
    private(set) var resorts: [Resort] = []
    private(set) var downloaded: Set<String> = []
    private(set) var reports: [ConditionReport] = []
    var patrolNumbers: [String: String] = [:] { didSet { UserDefaults.standard.set(patrolNumbers, forKey: "patrolNumbers") } }
    @ObservationIgnored private var maps: [String: ResortMap] = [:]
    /// Downloads in flight, so several days at one resort share a single request.
    @ObservationIgnored private var loading: [String: Task<ResortMap, Error>] = [:]

    static let demoID = "cypress"

    private func mapURL(_ id: String) -> URL { Disk.dir("maps").appendingPathComponent("\(id).json") }
    private var reportsURL: URL { Disk.root.appendingPathComponent("reports.json") }
    private var customURL: URL { Disk.root.appendingPathComponent("resorts.json") }

    init() {
        if let url = Bundle.main.url(forResource: "resorts", withExtension: "json"), let list = Disk.read([Resort].self, url) { resorts = list }
        resorts += Disk.read([Resort].self, customURL) ?? []
        reports = Disk.read([ConditionReport].self, reportsURL) ?? []
        patrolNumbers = UserDefaults.standard.dictionary(forKey: "patrolNumbers") as? [String: String] ?? [:]
        refreshDownloaded()
    }

    private func refreshDownloaded() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Disk.dir("maps").path)) ?? []
        downloaded = Set(files.map { ($0 as NSString).deletingPathExtension })
    }

    var demoResort: Resort { resorts.first { $0.id == ResortStore.demoID } ?? Resort(id: "cypress", name: "Cypress Mountain", region: "British Columbia", country: "CA", lat: 49.396, lon: -123.204, radius: 3500) }

    func resort(_ id: String?) -> Resort? { resorts.first { $0.id == id } }

    /// The closest catalogue resort within 12 km, used to name a recording.
    func nearest(to c: Coord) -> Resort? {
        resorts.map { ($0, Geo.distance(c, $0.coord)) }.filter { $0.1 < 12_000 }.min { $0.1 < $1.1 }?.0
    }

    /// The bundled map for the demo resort, already oriented.
    func bundledDemoMap() -> ResortMap {
        if let m = maps["bundle"] { return m }
        var m = Bundle.main.url(forResource: "demo_resort_map", withExtension: "json").flatMap { Disk.read(ResortMap.self, $0) } ?? SkiDaySimulator.testHill()
        m.orient()
        maps["bundle"] = m
        return m
    }

    func cachedMap(_ id: String) -> ResortMap? {
        if let m = maps[id] { return m }
        if let m = Disk.read(ResortMap.self, mapURL(id)) { maps[id] = m; return m }
        if id == ResortStore.demoID {
            let m = bundledDemoMap()
            maps[id] = m
            return m
        }
        return nil
    }

    /// Returns the cached map, or downloads trails and lifts and then their elevations.
    /// `persist` keeps the result on disk for offline use; without it the map only lasts for this launch.
    ///
    /// Runs on the main actor so that many days asking for the same resort at once, as happens when a season is
    /// imported, find the download already in flight instead of each starting their own.
    @MainActor
    func map(for resort: Resort, refresh: Bool = false, persist: Bool = true) async throws -> ResortMap {
        if !refresh, let m = cachedMap(resort.id) { return m }
        if let running = loading[resort.id] { return try await running.value }
        let task = Task.detached { () throws -> ResortMap in
            let q = OverpassParser.query(center: resort.coord, radius: resort.radius)
            let data = try await Overpass.run(q)
            let map = try OverpassParser.parse(data)
            // Nothing mapped is an answer worth showing, but not one worth saving: the catalogue centre may be
            // off, or the area may simply not be mapped yet.
            guard !map.trails.isEmpty || !map.lifts.isEmpty else { throw NothingMapped(km: resort.radius / 1000) }
            return map
        }
        loading[resort.id] = task
        defer { loading[resort.id] = nil }
        let map = try await task.value
        maps[resort.id] = map
        if persist {
            Disk.write(map, mapURL(resort.id))
            refreshDownloaded()
        }
        return map
    }

    /// Adds elevations to a map that only has geometry, then orients trails downhill and lifts uphill.
    ///
    /// The free elevation service allows roughly 600 points a minute, so each way is sampled at a few
    /// points (always both ends) and the vertices between are interpolated along its length.
    func addElevation(to resort: Resort, persist: Bool) async -> ResortMap? {
        guard var map = cachedMap(resort.id), !map.hasElevation else { return cachedMap(resort.id) }
        let ways = map.trails.map(\.coords) + map.lifts.map(\.coords)
        guard !ways.isEmpty else { return map }
        let per = max(2, min(5, 520 / ways.count))
        // When even two points per way is too many, sample the lifts and the longest trails only.
        let budget = 520 / per
        var chosen = Set(map.trails.count..<ways.count)
        for i in map.trails.indices.sorted(by: { map.trails[$0].length > map.trails[$1].length }) where chosen.count < budget { chosen.insert(i) }
        var picks: [(way: Int, index: Int)] = []
        for (w, coords) in ways.enumerated() where chosen.contains(w) {
            let n = coords.count
            let k = min(per, n)
            for j in 0..<k { picks.append((w, k == 1 ? 0 : Int((Double(j) / Double(k - 1) * Double(n - 1)).rounded()))) }
        }
        guard let e = try? await ElevationService.elevations(for: picks.map { ways[$0.way][$0.index] }) else { return map }
        var sampled: [Int: [(Int, Double)]] = [:]
        for (p, z) in zip(picks, e) { sampled[p.way, default: []].append((p.index, z)) }
        func fill(_ coords: [Coord], _ known: [(Int, Double)]) -> [Double] {
            var cum = [0.0]
            for i in 1..<coords.count { cum.append(cum[i - 1] + Geo.distance(coords[i - 1], coords[i])) }
            var out = [Double](repeating: known[0].1, count: coords.count)
            for (a, b) in zip(known, known.dropFirst()) where b.0 > a.0 {
                let span = cum[b.0] - cum[a.0]
                for i in a.0...b.0 { out[i] = a.1 + (b.1 - a.1) * (span > 0 ? (cum[i] - cum[a.0]) / span : 0) }
            }
            return out
        }
        for t in map.trails.indices { if let k = sampled[t] { map.trails[t].elevs = fill(map.trails[t].coords, k) } }
        for l in map.lifts.indices { if let k = sampled[map.trails.count + l] { map.lifts[l].elevs = fill(map.lifts[l].coords, k) } }
        map.attribution = "© OpenStreetMap contributors · elevation: Copernicus DEM via Open-Meteo"
        map.orient()
        maps[resort.id] = map
        if persist || downloaded.contains(resort.id) {
            Disk.write(map, mapURL(resort.id))
            refreshDownloaded()
        }
        return map
    }

    /// Writes an already-loaded map to disk so it is there without a connection.
    func keepOffline(_ id: String) {
        guard let m = maps[id] else { return }
        Disk.write(m, mapURL(id))
        refreshDownloaded()
    }

    func removeDownload(_ id: String) {
        try? FileManager.default.removeItem(at: mapURL(id))
        maps[id] = nil
        refreshDownloaded()
    }

    func addCustom(_ r: Resort) {
        guard !resorts.contains(where: { $0.id == r.id }) else { return }
        resorts.append(r)
        let bundled = Set((Bundle.main.url(forResource: "resorts", withExtension: "json").flatMap { Disk.read([Resort].self, $0) } ?? []).map(\.id))
        Disk.write(resorts.filter { !bundled.contains($0.id) }, customURL)
    }

    /// Looks up ski areas mapped in OpenStreetMap near a point.
    func search(near c: Coord, radiusKm: Int = 60) async throws -> [Resort] {
        struct Response: Decodable {
            struct Element: Decodable {
                struct Center: Decodable { var lat: Double; var lon: Double }
                var type: String
                var id: Int
                var center: Center?
                var tags: [String: String]?
            }
            var elements: [Element]
            var remark: String?
        }
        let q = "[out:json][timeout:25];(way[\"landuse\"=\"winter_sports\"][\"name\"](around:\(radiusKm * 1000),\(c.lat),\(c.lon));relation[\"landuse\"=\"winter_sports\"][\"name\"](around:\(radiusKm * 1000),\(c.lat),\(c.lon)););out center tags;"
        let data = try await Overpass.run(q)
        let r = try JSONDecoder().decode(Response.self, from: data)
        if let remark = r.remark, r.elements.isEmpty { throw OverpassParser.Failure.serverGaveUp(remark) }
        return r.elements.compactMap { e in
            guard let ctr = e.center, let name = e.tags?["name"] else { return nil }
            return Resort(id: "osm-\(e.type.prefix(1))\(e.id)", name: name, region: "", country: e.tags?["addr:country"] ?? "", lat: ctr.lat, lon: ctr.lon, radius: 5000)
        }.sorted { Geo.distance(c, $0.coord) < Geo.distance(c, $1.coord) }
    }

    func reports(for id: String) -> [ConditionReport] {
        (reports.filter { $0.resortID == id } + SampleFeed.reports(for: id)).sorted { $0.date > $1.date }
    }

    func add(_ r: ConditionReport) {
        reports.append(r)
        Disk.write(reports, reportsURL)
    }
}

/// A hash that is the same on every launch, unlike `hashValue`.
func stableHash(_ s: String) -> UInt64 { s.utf8.reduce(1469598103934665603) { ($0 ^ UInt64($1)) &* 1099511628211 } }

/// Built-in stand-ins for things that need a server: other riders' reports, friends, and lift status.
enum SampleFeed {
    static func reports(for id: String) -> [ConditionReport] {
        var rng = SeededRandom(seed: stableHash(id) % 10_000 + 17)
        let notes = [
            "Top third skiing great, lower mountain a bit scraped by the afternoon.", "Fresh corduroy first thing, lines built after ten.",
            "Soft in the trees, firm on the main runs.", "Flat light up high, better below the mid station.",
        ]
        let names = ["Mika", "Jo", "Sam R.", "Dana"]
        return (0..<3).map { i in
            ConditionReport(
                resortID: id, date: Date().addingTimeInterval(-Double(i) * 86400 * rng.range(0.6, 1.6) - 7200), author: names[i % names.count],
                surface: ConditionReport.surfaces[Int(rng.next() % 5)], crowd: ConditionReport.crowds[Int(rng.next() % 4)],
                note: notes[Int(rng.next() % UInt64(notes.count))], rating: 3 + Int(rng.next() % 3), isSample: true)
        }
    }
}

enum LiftState: String {
    case open, hold, closed
    var label: String { rawValue.capitalized }
}

/// Where live lift status would come from. No open feed exists, so the only provider is a simulated one.
protocol LiftStatusProvider {
    var isSimulated: Bool { get }
    func status(for lifts: [Lift]) async -> [String: LiftState]
}

struct SimulatedLiftStatus: LiftStatusProvider {
    var isSimulated: Bool { true }
    func status(for lifts: [Lift]) async -> [String: LiftState] {
        var out: [String: LiftState] = [:]
        let hour = Calendar.current.component(.hour, from: Date())
        for l in lifts {
            let h = Int(stableHash(l.id) % 10)
            out[l.id] = (hour < 8 || hour >= 17) ? .closed : (h == 0 ? .hold : h == 1 ? .closed : .open)
        }
        return out
    }
}

struct Friend: Hashable, Identifiable {
    var id: String
    var name: String
    var totals: Totals
    /// Where they are on the hill right now, if they are sharing.
    var position: Coord?
    var activity: String?
    var color: Int
}

/// Where friends and their season totals would come from. A real implementation needs accounts and a server.
protocol FriendsService {
    var isSimulated: Bool { get }
    func friends(on map: ResortMap?) async -> [Friend]
}

struct SimulatedFriends: FriendsService {
    var isSimulated: Bool { true }

    func friends(on map: ResortMap?) async -> [Friend] {
        let names = ["Priya", "Marco", "Lena", "Theo", "Aiko", "Sam"]
        var rng = SeededRandom(seed: 91)
        return names.enumerated().map { i, name in
            var t = Totals()
            t.days = Int(rng.range(3, 16))
            t.runs = t.days * Int(rng.range(9, 22))
            t.vertical = Double(t.days) * rng.range(2800, 7500)
            t.distance = t.vertical * rng.range(4.2, 6.5)
            t.topSpeed = rng.range(14, 26)
            t.runTime = Double(t.runs) * rng.range(200, 320)
            t.tallestRun = rng.range(280, 900)
            t.bestDayVertical = t.vertical / Double(t.days) * rng.range(1.2, 1.7)
            var pos: Coord?
            var activity: String?
            if let map, i < 4 {
                // Place sharing friends part-way along a lift or trail so the map has something to show.
                let minute = Date().timeIntervalSinceReferenceDate / 60
                if i % 2 == 0, !map.lifts.isEmpty {
                    let l = map.lifts[i % map.lifts.count]
                    let f = (minute / 7 + Double(i) * 0.3).truncatingRemainder(dividingBy: 1)
                    pos = point(along: l.coords, f)
                    activity = "Riding \(l.name)"
                } else if !map.trails.isEmpty {
                    let tr = map.trails[(i * 7) % map.trails.count]
                    let f = (minute / 4 + Double(i) * 0.2).truncatingRemainder(dividingBy: 1)
                    pos = point(along: tr.coords, f)
                    activity = tr.name.isEmpty ? "On a run" : "Skiing \(tr.name)"
                }
            }
            return Friend(id: "f\(i)", name: name, totals: t, position: pos, activity: activity, color: i)
        }
    }

    private func point(along line: [Coord], _ f: Double) -> Coord? {
        guard line.count > 1 else { return line.first }
        let x = f * Double(line.count - 1)
        let i = min(line.count - 2, Int(x))
        return Geo.lerp(line[i], line[i + 1], x - Double(i))
    }
}
