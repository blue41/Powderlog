import Foundation

/// What a GPX or KML file can contain: timed tracks, untimed route lines, and named points.
struct ImportedFile: Sendable {
    struct Waypoint: Hashable, Sendable {
        var name: String
        var coord: Coord
        var alt: Double?
    }

    struct Line: Hashable, Sendable {
        var name: String
        var coords: [Coord]
        var elevs: [Double]
    }

    /// Tracks whose points carry timestamps, usable as recordings.
    var tracks: [[TrackPoint]] = []
    /// Lines without usable timestamps, usable as planned routes.
    var routes: [Line] = []
    var waypoints: [Waypoint] = []
    var name: String?
}

enum TrackFileError: Error, LocalizedError {
    case unreadable(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .unreadable(let why): "This file could not be read: \(why)"
        case .empty: "This file has no tracks, routes or waypoints."
        }
    }
}

enum GPX {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func parseDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return iso.date(from: t) ?? isoFractional.date(from: t)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Writes a GPX 1.1 track. Speed and heart rate go in extensions most tools understand.
    static func export(points: [TrackPoint], name: String, creator: String = "Powderlog") -> String {
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        s += "<gpx version=\"1.1\" creator=\"\(escape(creator))\" xmlns=\"http://www.topografix.com/GPX/1/1\" "
        s += "xmlns:gpxtpx=\"http://www.garmin.com/xmlschemas/TrackPointExtension/v1\">\n"
        if let f = points.first { s += "<metadata><name>\(escape(name))</name><time>\(iso.string(from: f.date))</time></metadata>\n" }
        s += "<trk><name>\(escape(name))</name><type>skiing</type><trkseg>\n"
        s.reserveCapacity(points.count * 150)
        for p in points {
            s += String(format: "<trkpt lat=\"%.7f\" lon=\"%.7f\"><ele>%.1f</ele>", p.lat, p.lon, p.alt)
            s += "<time>\(isoFractional.string(from: p.date))</time>"
            if p.speed >= 0 || p.hr != nil {
                s += "<extensions><gpxtpx:TrackPointExtension>"
                if p.speed >= 0 { s += String(format: "<gpxtpx:speed>%.2f</gpxtpx:speed>", p.speed) }
                if let h = p.hr { s += String(format: "<gpxtpx:hr>%.0f</gpxtpx:hr>", h) }
                s += "</gpxtpx:TrackPointExtension></extensions>"
            }
            s += "</trkpt>\n"
        }
        s += "</trkseg></trk>\n</gpx>\n"
        return s
    }

    static func exportRoute(name: String, coords: [Coord], elevs: [Double] = []) -> String {
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Powderlog\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n"
        s += "<rte><name>\(escape(name))</name>\n"
        for (i, c) in coords.enumerated() {
            s += String(format: "<rtept lat=\"%.7f\" lon=\"%.7f\">", c.lat, c.lon)
            if i < elevs.count { s += String(format: "<ele>%.1f</ele>", elevs[i]) }
            s += "</rtept>\n"
        }
        s += "</rte>\n</gpx>\n"
        return s
    }

    static func parse(_ data: Data) throws -> ImportedFile {
        let d = Delegate()
        let p = XMLParser(data: data)
        p.delegate = d
        guard p.parse() else { throw TrackFileError.unreadable(p.parserError?.localizedDescription ?? "not valid XML") }
        d.finish()
        if d.file.tracks.isEmpty, d.file.routes.isEmpty, d.file.waypoints.isEmpty { throw TrackFileError.empty }
        return d.file
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var file = ImportedFile()
        private var text = ""
        private var stack: [String] = []
        private var pt: (lat: Double, lon: Double, ele: Double?, time: Date?, speed: Double?, hr: Double?, name: String?)?
        private var segment: [(lat: Double, lon: Double, ele: Double?, time: Date?, speed: Double?, hr: Double?, name: String?)] = []
        private var lineName = ""

        private func local(_ n: String) -> String { n.split(separator: ":").last.map(String.init) ?? n }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let n = local(name)
            stack.append(n)
            text = ""
            if n == "trkpt" || n == "rtept" || n == "wpt" {
                pt = (Double(attributes["lat"] ?? "") ?? 0, Double(attributes["lon"] ?? "") ?? 0, nil, nil, nil, nil, nil)
            } else if n == "trk" || n == "rte" {
                lineName = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let n = local(name)
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { _ = stack.popLast(); text = "" }
            if pt != nil {
                switch n {
                case "ele": pt?.ele = Double(value)
                case "time": pt?.time = GPX.parseDate(value)
                case "speed": pt?.speed = Double(value)
                case "hr": pt?.hr = Double(value)
                case "name": pt?.name = value
                case "trkpt", "rtept": segment.append(pt!); pt = nil
                case "wpt":
                    let p = pt!
                    file.waypoints.append(.init(name: p.name ?? "Pin", coord: Coord(lat: p.lat, lon: p.lon), alt: p.ele))
                    pt = nil
                default: break
                }
                return
            }
            switch n {
            case "name":
                let parent = stack.dropLast().last
                if parent == "trk" || parent == "rte" { lineName = value } else if parent == "metadata" { file.name = value }
            case "trkseg", "rte", "trk": flush()
            default: break
            }
        }

        private func flush() {
            guard !segment.isEmpty else { return }
            defer { segment = [] }
            let timed = segment.filter { $0.time != nil }
            if timed.count >= 2, timed.count * 2 >= segment.count {
                let pts = timed.map { TrackPoint(t: $0.time!.timeIntervalSinceReferenceDate, lat: $0.lat, lon: $0.lon, alt: $0.ele ?? 0, speed: $0.speed ?? -1, hr: $0.hr) }
                    .sorted { $0.t < $1.t }
                file.tracks.append(pts)
            } else if segment.count >= 2 {
                file.routes.append(.init(
                    name: lineName.isEmpty ? (file.name ?? "Imported route") : lineName, coords: segment.map { Coord(lat: $0.lat, lon: $0.lon) },
                    elevs: segment.allSatisfy { $0.ele != nil } ? segment.map { $0.ele! } : []))
            }
        }

        func finish() { flush() }
    }
}

enum KML {
    static func parse(_ data: Data) throws -> ImportedFile {
        let d = Delegate()
        let p = XMLParser(data: data)
        p.delegate = d
        guard p.parse() else { throw TrackFileError.unreadable(p.parserError?.localizedDescription ?? "not valid XML") }
        if d.file.tracks.isEmpty, d.file.routes.isEmpty, d.file.waypoints.isEmpty { throw TrackFileError.empty }
        return d.file
    }

    /// "lon,lat[,alt]" tuples separated by whitespace.
    static func coordinates(_ s: String) -> [(Coord, Double?)] {
        s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }).compactMap { tuple in
            let parts = tuple.split(separator: ",").map { Double($0) }
            guard parts.count >= 2, let lon = parts[0], let lat = parts[1] else { return nil }
            return (Coord(lat: lat, lon: lon), parts.count > 2 ? parts[2] : nil)
        }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var file = ImportedFile()
        private var text = ""
        private var stack: [String] = []
        private var placemarkName = ""
        private var whens: [Date] = []
        private var gxCoords: [(Coord, Double?)] = []

        private func local(_ n: String) -> String { n.split(separator: ":").last.map(String.init) ?? n }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let n = local(name)
            stack.append(n); text = ""
            if n == "Placemark" { placemarkName = "" }
            if n == "Track" { whens = []; gxCoords = [] }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let n = local(name)
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { _ = stack.popLast(); text = "" }
            let parent = stack.dropLast().last
            switch n {
            case "name":
                if parent == "Placemark" { placemarkName = value } else if parent == "Document", file.name == nil { file.name = value }
            case "when": if let d = GPX.parseDate(value) { whens.append(d) }
            case "coord":
                // gx:coord is "lon lat alt" separated by spaces.
                let p = value.split(separator: " ").compactMap { Double($0) }
                if p.count >= 2 { gxCoords.append((Coord(lat: p[1], lon: p[0]), p.count > 2 ? p[2] : nil)) }
            case "Track":
                if whens.count == gxCoords.count, whens.count >= 2 {
                    file.tracks.append(zip(whens, gxCoords).map { TrackPoint(t: $0.timeIntervalSinceReferenceDate, lat: $1.0.lat, lon: $1.0.lon, alt: $1.1 ?? 0) })
                }
            case "coordinates":
                let cs = KML.coordinates(value)
                if parent == "Point", let c = cs.first {
                    file.waypoints.append(.init(name: placemarkName.isEmpty ? "Pin" : placemarkName, coord: c.0, alt: c.1))
                } else if cs.count >= 2 {
                    file.routes.append(.init(
                        name: placemarkName.isEmpty ? "Imported route" : placemarkName, coords: cs.map(\.0),
                        elevs: cs.allSatisfy { ($0.1 ?? 0) != 0 } ? cs.map { $0.1! } : []))
                }
            default: break
            }
        }
    }
}

/// Compact on-disk form for a day's points: a flat array of doubles, six per point.
enum TrackCodec {
    static func encode(_ pts: [TrackPoint]) -> Data {
        var flat = [Double]()
        flat.reserveCapacity(pts.count * 6)
        for p in pts { flat.append(contentsOf: [p.t, p.lat, p.lon, p.alt, p.speed, p.hr ?? -1]) }
        return flat.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func decode(_ data: Data) -> [TrackPoint] {
        let n = data.count / MemoryLayout<Double>.size
        guard n >= 6 else { return [] }
        var flat = [Double](repeating: 0, count: n)
        _ = flat.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        var out = [TrackPoint]()
        out.reserveCapacity(n / 6)
        var i = 0
        while i + 5 < n {
            out.append(TrackPoint(t: flat[i], lat: flat[i + 1], lon: flat[i + 2], alt: flat[i + 3], speed: flat[i + 4], hr: flat[i + 5] < 0 ? nil : flat[i + 5]))
            i += 6
        }
        return out
    }
}
