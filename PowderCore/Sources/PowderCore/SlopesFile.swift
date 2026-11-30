import Foundation

/// Reads the backup file the Slopes app exports for a recording ("Export As → Slopes File").
///
/// The format is not published. What is implemented here comes from two public write-ups by Slopes users:
/// the file is a zip holding `GPS.csv` and/or `RawGPS.csv` (no header; Unix time, latitude, longitude, altitude,
/// course, speed, then two accuracy figures) and `Metadata.xml`, whose `Action` elements give each lift ride and
/// run with `start`, `end`, `type` and `numberOfType`. Everything else in the metadata is read on a best-effort
/// basis, because its names are not documented. The figures Slopes stored for each run, lift ride and recording
/// (`distance`, `vertical`, `topSpeed` and so on, in metres and seconds) were checked against real exports from
/// Slopes builds 8988 to 9797.
struct SlopesFile: Sendable {
    /// What Slopes itself measured for a run or lift ride. A day imported from the file shows these instead of
    /// figures re-measured from the track, so it reads the same as it does in the Slopes logbook.
    struct Recorded: Hashable, Sendable {
        var duration: TimeInterval?
        var distance: Double?
        /// Metres dropped on a run or climbed on a lift.
        var vertical: Double?
        var topSpeed: Double?
        var avgSpeed: Double?
        var minAlt: Double?
        var maxAlt: Double?

        var isEmpty: Bool { self == Recorded() }

        /// Replaces the measured figures with the recorded ones, field by field, where the file had them.
        func apply(to s: inout SegmentStats, kind: SegmentKind) {
            if let duration { s.duration = duration }
            if let distance { s.distance = distance }
            if let vertical { s.vertical = vertical }
            if let topSpeed { s.topSpeed = topSpeed }
            if let avgSpeed { s.avgSpeed = avgSpeed }
            if let minAlt, let maxAlt {
                s.startAlt = kind == .lift ? minAlt : maxAlt
                s.endAlt = kind == .lift ? maxAlt : minAlt
            }
            if distance != nil || vertical != nil {
                s.avgPitch = s.distance > 0 ? atan2(s.vertical, s.distance) * 180 / .pi : 0
                if kind == .run { s.maxPitch = max(s.maxPitch, s.avgPitch) }
            }
        }
    }

    /// A lift ride or run as Slopes recorded it.
    struct Action: Hashable, Sendable {
        var kind: SegmentKind
        var start: TimeInterval
        var end: TimeInterval
        var number: Int?
        var recorded = Recorded()
    }

    var points: [TrackPoint] = []
    var actions: [Action] = []
    var locationName: String?
    var sport: Sport?
    /// Which of the two GPS files the points came from.
    var gpsFile = ""
    /// Slopes' own id for the recording; the same recording exported twice carries the same one.
    var identifier: String?
    /// The resort's offset from UTC in hours, which decides the calendar day the recording belongs to.
    var zoneHours: Double?
    /// Day figures Slopes stored that cannot be worked out from the runs and lift rides.
    var totals = RecordedTotals()
    /// How many files this was joined from.
    var pieces = 1
    /// When it was joined from several files, the stretch of time each one covered.
    var parts: [ClosedRange<TimeInterval>] = []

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
            file.identifier = m.identifier
            file.zoneHours = m.zoneHours
            file.totals = m.totals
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

    struct Metadata {
        var actions: [Action] = []
        var locationName: String?
        var sport: Sport?
        var identifier: String?
        var zoneHours: Double?
        var totals = RecordedTotals()
    }

    static func parseMetadata(_ data: Data) -> Metadata {
        let d = MetadataDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = d
        parser.parse()
        return Metadata(actions: d.actions.sorted { $0.start < $1.start }, locationName: d.locationName, sport: d.sport, identifier: d.identifier, zoneHours: d.zoneHours, totals: d.totals)
    }

    private final class MetadataDelegate: NSObject, XMLParserDelegate {
        var actions: [Action] = []
        var locationName: String?
        var sport: Sport?
        var identifier: String?
        var zoneHours: Double?
        var totals = RecordedTotals()

        /// A measurement attribute: a plain number that is not negative.
        private func number(_ attrs: [String: String], _ key: String) -> Double? {
            guard let v = attrs[key].flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }), v.isFinite, v >= 0 else { return nil }
            return v
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            let attrs = Dictionary(attributes.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
            if name.lowercased() == "action" {
                guard let type = attrs["type"]?.lowercased(), let s = attrs["start"].flatMap(SlopesFile.parseDate), let e = attrs["end"].flatMap(SlopesFile.parseDate), e > s else { return }
                let kind: SegmentKind? = type == "run" ? .run : type == "lift" ? .lift : nil
                guard let kind else { return }
                let recorded = Recorded(
                    duration: number(attrs, "duration"), distance: number(attrs, "distance"), vertical: number(attrs, "vertical"), topSpeed: number(attrs, "topspeed"),
                    avgSpeed: number(attrs, "avgspeed"), minAlt: number(attrs, "minalt"), maxAlt: number(attrs, "maxalt"))
                actions.append(Action(kind: kind, start: s.timeIntervalSinceReferenceDate, end: e.timeIntervalSinceReferenceDate, number: attrs["numberoftype"].flatMap(Int.init), recorded: recorded))
                return
            }
            if name.lowercased() == "activity" {
                identifier = attrs["identifier"].flatMap { $0.isEmpty ? nil : $0.lowercased() }
                zoneHours = attrs["timezoneoffset"].flatMap { Double($0) }.flatMap { abs($0) <= 14 ? $0 : nil }
                totals.duration = number(attrs, "duration")
                totals.peakAltitude = number(attrs, "peakaltitude")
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
                // Current builds write numbers instead of names, and no list of them is published. The one pair
                // identified so far, from a snowboarder's own exports, is sport 1 with equipment 2.
                else if attrs["sport"] == "1", attrs["equipment"] == "2" { sport = .snowboard }
            }
        }
    }
}

extension SlopesFile {
    /// When the recording began, in seconds since the reference date.
    var startTime: TimeInterval { min(points.first?.t ?? .greatestFiniteMagnitude, actions.first?.start ?? .greatestFiniteMagnitude) }
    var endTime: TimeInterval { max(points.last?.t ?? -.greatestFiniteMagnitude, actions.last?.end ?? -.greatestFiniteMagnitude) }

    /// The calendar day at the resort, counted in days since the Unix epoch. Without a recorded offset the
    /// longitude gives one that is close enough to keep an evening session on its own day.
    var localDay: Int {
        let zone = zoneHours ?? ((points.first?.lon ?? 0) / 15).rounded()
        return Int(((startTime + SlopesFile.epochOffset + zone * 3600) / 86400).rounded(.down))
    }

    /// Slopes starts a new file each time recording is stopped and started again, so one day out can arrive as
    /// several files. Joins files from the same place and the same calendar day there whose recordings do not
    /// overlap; their runs, lift rides and figures are kept as they are and only put in time order.
    /// A recording that appears twice (same Slopes id) is counted in `repeats` and used once.
    static func joined(_ files: [SlopesFile]) -> (days: [SlopesFile], repeats: Int) {
        var seen = Set<String>(), repeats = 0
        var groups: [[SlopesFile]] = []
        for file in files.sorted(by: { $0.startTime < $1.startTime }) {
            if let id = file.identifier, !seen.insert(id).inserted { repeats += 1; continue }
            let place = file.locationName?.trimmingCharacters(in: .whitespaces).lowercased()
            let fits = groups.firstIndex { group in
                guard let first = group.first, first.localDay == file.localDay, first.locationName?.trimmingCharacters(in: .whitespaces).lowercased() == place else { return false }
                if let a = first.points.first, let b = file.points.first, Geo.distance(a.coord, b.coord) > 30_000 { return false }
                return group.allSatisfy { file.startTime > $0.endTime || file.endTime < $0.startTime }
            }
            if let fits { groups[fits].append(file) } else { groups.append([file]) }
        }
        let days = groups.map { group -> SlopesFile in
            guard group.count > 1, var day = group.first else { return group[0] }
            let ordered = group.flatMap(\.points).sorted { $0.t < $1.t }
            var unique: [TrackPoint] = []
            unique.reserveCapacity(ordered.count)
            for p in ordered where unique.last.map({ p.t > $0.t }) ?? true { unique.append(p) }
            day.points = unique
            day.actions = group.flatMap(\.actions).sorted { $0.start < $1.start }
            day.sport = group.compactMap(\.sport).first
            day.pieces = group.count
            day.parts = group.map { $0.startTime...max($0.startTime, $0.endTime) }
            // A total is only known for the day when every piece has it.
            let durations = group.compactMap(\.totals.duration)
            day.totals.duration = durations.count == group.count ? durations.reduce(0, +) : nil
            day.totals.peakAltitude = group.compactMap(\.totals.peakAltitude).max()
            return day
        }
        return (days, repeats)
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
