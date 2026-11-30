import Foundation

/// Reads the backup file the Slopes app exports for a recording ("Export As → Slopes File").
///
/// The format is not published. What is implemented here comes from two public write-ups by Slopes users:
/// the file is a zip holding `GPS.csv` and/or `RawGPS.csv` (no header; Unix time, latitude, longitude, altitude,
/// course, speed, then two accuracy figures) and `Metadata.xml`, whose `Action` elements give each lift ride and
/// run with `start`, `end`, `type` and `numberOfType`. Everything else in the metadata is read on a best-effort
/// basis, because its names are not documented.
struct SlopesFile: Sendable {
    /// A lift ride or run as Slopes recorded it.
    struct Action: Hashable, Sendable {
        var kind: SegmentKind
        var start: TimeInterval
        var end: TimeInterval
        var number: Int?
    }

    var points: [TrackPoint] = []
    var actions: [Action] = []
    var locationName: String?
    var sport: Sport?
    /// Which of the two GPS files the points came from.
    var gpsFile = ""

    var runCount: Int { actions.filter { $0.kind == .run }.count }

    /// Seconds between the Unix epoch and the reference date that track times count from.
    static let epochOffset: TimeInterval = 978_307_200

    /// True when a zip archive is a Slopes backup, whatever its file name says.
    static func matches(_ entries: [Zip.Entry]) -> Bool {
        entries.contains { ["gps.csv", "rawgps.csv"].contains($0.baseName.lowercased()) }
    }

    static func parse(_ data: Data) throws -> SlopesFile {
        let entries = try Zip.entries(data)
        func entry(_ name: String) -> Zip.Entry? { entries.first { $0.baseName.lowercased() == name } }
        // GPS.csv is the track Slopes itself uses; RawGPS.csv is every fix before any clean-up.
        guard let gps = entry("gps.csv") ?? entry("rawgps.csv") else { throw TrackFileError.unreadable("it has no GPS.csv inside, so it does not look like a Slopes file") }
        var file = SlopesFile()
        file.gpsFile = gps.baseName
        file.points = parseCSV(String(decoding: try Zip.extract(gps, from: data), as: UTF8.self))
        if file.points.count < 2, gps.baseName.lowercased() == "gps.csv", let raw = entry("rawgps.csv") {
            file.gpsFile = raw.baseName
            file.points = parseCSV(String(decoding: try Zip.extract(raw, from: data), as: UTF8.self))
        }
        guard file.points.count >= 2 else { throw TrackFileError.unreadable("its GPS file has no usable points") }
        if let meta = entry("metadata.xml"), let xml = try? Zip.extract(meta, from: data) {
            let m = parseMetadata(xml)
            file.actions = m.actions
            file.locationName = m.locationName
            file.sport = m.sport
        }
        return file
    }

    /// One fix per line: time, latitude, longitude, altitude, course, speed, horizontal accuracy, vertical accuracy.
    static func parseCSV(_ text: String) -> [TrackPoint] {
        var out: [TrackPoint] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
            // A header or a malformed line simply fails to parse as numbers and is skipped.
            guard f.count >= 4, let time = f[0], let lat = f[1], let lon = f[2], let alt = f[3] else { continue }
            guard abs(lat) <= 90, abs(lon) <= 180, !(lat == 0 && lon == 0), time > epochOffset else { continue }
            // Fixes the phone itself rated as worse than 100 m would only add noise.
            if f.count > 6, let accuracy = f[6], accuracy > 100 { continue }
            let speed = f.count > 5 ? f[5] ?? -1 : -1
            out.append(TrackPoint(t: time - epochOffset, lat: lat, lon: lon, alt: alt, speed: speed >= 0 ? speed : -1))
        }
        out.sort { $0.t < $1.t }
        var unique: [TrackPoint] = []
        unique.reserveCapacity(out.count)
        for p in out where unique.last.map({ p.t > $0.t }) ?? true { unique.append(p) }
        return unique
    }

    private static let actionDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return f
    }()

    static func parseDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = actionDate.date(from: t) ?? GPX.parseDate(t) { return d }
        if let seconds = Double(t), seconds > epochOffset { return Date(timeIntervalSince1970: seconds) }
        return nil
    }

    static func parseMetadata(_ data: Data) -> (actions: [Action], locationName: String?, sport: Sport?) {
        let d = MetadataDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = d
        parser.parse()
        return (d.actions.sorted { $0.start < $1.start }, d.locationName, d.sport)
    }

    private final class MetadataDelegate: NSObject, XMLParserDelegate {
        var actions: [Action] = []
        var locationName: String?
        var sport: Sport?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let attrs = Dictionary(attributes.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
            if name.lowercased() == "action" {
                guard let type = attrs["type"]?.lowercased(), let s = attrs["start"].flatMap(SlopesFile.parseDate), let e = attrs["end"].flatMap(SlopesFile.parseDate), e > s else { return }
                let kind: SegmentKind? = type == "run" ? .run : type == "lift" ? .lift : nil
                guard let kind else { return }
                actions.append(Action(kind: kind, start: s.timeIntervalSinceReferenceDate, end: e.timeIntervalSinceReferenceDate, number: attrs["numberoftype"].flatMap(Int.init)))
                return
            }
            // The names below are guesses at undocumented attributes; a miss just leaves the value empty.
            if locationName == nil {
                locationName = ["locationname", "resortname", "location", "resort"].compactMap { attrs[$0] }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            }
            if sport == nil, let value = ["sport", "sporttype", "activitytype", "equipment"].compactMap({ attrs[$0]?.lowercased() }).first {
                if value.contains("snowboard") || value.contains("board") { sport = .snowboard }
                else if value.contains("tele") { sport = .telemark }
                else if value.contains("nordic") || value.contains("cross") { sport = .nordic }
                else if value.contains("ski") { sport = .ski }
            }
        }
    }
}

extension ImportedFile {
    /// Joins a file's timed tracks into outings. Some exports write every lift ride and run as its own track or
    /// segment; pieces less than `maxGap` apart belong to the same day and must not become a day each.
    func days(maxGap: TimeInterval = 5 * 3600) -> [[TrackPoint]] {
        let sorted = tracks.filter { !$0.isEmpty }.sorted { $0[0].t < $1[0].t }
        var out: [[TrackPoint]] = []
        for track in sorted {
            if let last = out.last?.last, track[0].t - last.t < maxGap { out[out.count - 1] += track } else { out.append(track) }
        }
        return out.map { day in
            let ordered = day.sorted { $0.t < $1.t }
            var unique: [TrackPoint] = []
            unique.reserveCapacity(ordered.count)
            for p in ordered where unique.last.map({ p.t > $0.t }) ?? true { unique.append(p) }
            return unique
        }
    }
}
