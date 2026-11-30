import Foundation
import UniformTypeIdentifiers

/// One outing read from a file, before it is matched to a resort and stored.
struct ParsedDay: Sendable {
    var points: [TrackPoint]
    /// Runs and lift rides the exporting app had already worked out.
    var boundaries: [SlopesFile.Action] = []
    var title: String?
    var sport: Sport?
    /// How many runs this app's own detection finds on the same track, for comparison with `boundaries`.
    var ownRuns: Int?
    /// The Slopes backup the day came from, with the figures Slopes stored for it.
    var slopes: SlopesFile?

    /// A day from one Slopes backup, or from several that were joined into one day.
    init(slopes file: SlopesFile) {
        points = file.points
        boundaries = file.actions
        title = file.locationName
        sport = file.sport
        slopes = file
        if !file.actions.isEmpty { ownRuns = Segmenter().segments(for: file.points).filter { $0.kind == .run }.count }
    }

    init(points: [TrackPoint]) { self.points = points }
}

/// What one file, or one file inside an archive, turned out to hold.
struct ParsedFile: Sendable {
    var label: String
    var days: [ParsedDay] = []
    /// Routes and waypoints from GPX and KML files.
    var extras: ImportedFile?
    var error: String?
}

/// Reads GPX, KML and Slopes backup files, and zip archives or folders full of them.
enum FileImport {
    static let extensions: Set<String> = ["gpx", "kml", "slopes", "zip"]

    /// File types offered in the picker. `.data` is included on purpose: Slopes' backup type is not one this app can
    /// name in advance, and a picker that greys out the file someone came to import is worse than one that lets
    /// them choose something unreadable and says so.
    static var fileTypes: [UTType] {
        ([UTType(filenameExtension: "gpx"), UTType(filenameExtension: "kml"), UTType(filenameExtension: "slopes"), .zip, .xml, .data] as [UTType?]).compactMap { $0 }
    }

    /// Replaces folders with the importable files inside them, in name order.
    static func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { out.append(url); continue }
            if isDir.boolValue {
                let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                var inside: [URL] = []
                while let f = walker?.nextObject() as? URL { if extensions.contains(f.pathExtension.lowercased()) { inside.append(f) } }
                out += inside.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            } else {
                out.append(url)
            }
        }
        return out
    }

    /// Parses a file by what it contains rather than what it is called.
    static func parse(_ data: Data, name: String, depth: Int = 0) -> [ParsedFile] {
        do {
            if Zip.looksLikeZip(data) {
                let entries = try Zip.entries(data)
                if SlopesFile.matches(entries) {
                    return [ParsedFile(label: name, days: [ParsedDay(slopes: try SlopesFile.parse(data))])]
                }
                // An ordinary archive: import whatever importable files it holds.
                guard depth < 2 else { return [ParsedFile(label: name, error: "archives nested this deep are not opened")] }
                var out: [ParsedFile] = []
                for e in entries.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                    let ext = (e.baseName as NSString).pathExtension.lowercased()
                    guard !e.isDirectory, extensions.contains(ext), !e.name.hasPrefix("__MACOSX"), !e.baseName.hasPrefix(".") else { continue }
                    do { out += parse(try Zip.extract(e, from: data), name: e.baseName, depth: depth + 1) } catch {
                        out.append(ParsedFile(label: e.baseName, error: error.localizedDescription))
                    }
                }
                return out.isEmpty ? [ParsedFile(label: name, error: "nothing inside it is a GPX, KML or Slopes file")] : out
            }
            let head = String(decoding: data.prefix(2048), as: UTF8.self).lowercased()
            let isKML = (name as NSString).pathExtension.lowercased() == "kml" || head.contains("<kml")
            let file = isKML ? try KML.parse(data) : try GPX.parse(data)
            return [ParsedFile(label: name, days: file.days().map { ParsedDay(points: $0) }, extras: file)]
        } catch {
            return [ParsedFile(label: name, error: error.localizedDescription)]
        }
    }
}

extension AppModel {
    struct ImportSummary {
        var days = 0
        var routes = 0
        var pins = 0
        /// Items left out because the same thing was already there.
        var duplicates = 0
        /// Files that could not be read, each with its reason.
        var failures: [String] = []
        /// Days whose runs and lifts were taken from a Slopes file.
        var slopesDays = 0
        /// Of those, days where this app's own detection counted the same number of runs.
        var slopesAgree = 0
        /// Days that were already here and took their runs and lifts from a Slopes file.
        var upgraded = 0
        /// Slopes files that were parts of a day and were joined with the rest of it.
        var joinedFiles = 0
        /// Days those files became.
        var joinedDays = 0

        var text: String {
            var parts: [String] = []
            if days > 0 { parts.append("\(days) day\(days == 1 ? "" : "s")") }
            if routes > 0 { parts.append("\(routes) route\(routes == 1 ? "" : "s")") }
            if pins > 0 { parts.append("\(pins) pin\(pins == 1 ? "" : "s")") }
            let dup = duplicates > 0 ? "\(duplicates) already here, skipped" : nil
            var lines: [String] = []
            if parts.isEmpty { lines.append(dup.map { "Nothing new: \($0)." } ?? (upgraded > 0 ? "No new days." : failures.isEmpty ? "Nothing to import." : "Nothing imported.")) } else {
                lines.append("Imported " + parts.joined(separator: ", ") + (dup.map { " (\($0))" } ?? "") + ".")
            }
            if slopesDays > 0 {
                lines.append("Runs and lifts were kept as Slopes recorded them on \(slopesDays) day\(slopesDays == 1 ? "" : "s"). Powderlog's own detection counts the same number of runs on \(slopesAgree) of \(slopesDays).")
            }
            if joinedDays > 0 {
                lines.append("\(joinedFiles) Slopes files were parts of \(joinedDays == 1 ? "the same day" : "\(joinedDays) days") and were joined.")
            }
            if upgraded > 0 {
                lines.append("\(upgraded) day\(upgraded == 1 ? "" : "s") already in your logbook now use\(upgraded == 1 ? "s" : "") Slopes' runs and lifts.")
            }
            if !failures.isEmpty {
                lines.append("\(failures.count) file\(failures.count == 1 ? "" : "s") could not be read:\n" + failures.prefix(6).joined(separator: "\n") + (failures.count > 6 ? "\n…and \(failures.count - 6) more" : ""))
            }
            return lines.joined(separator: "\n\n")
        }
    }

    /// Real days already in the logbook that cover most of a stretch of time, wherever they came from.
    /// Sample and demo days are made up, so they never stand in the way of a real one.
    func days(overlapping start: Date, _ end: Date) -> [Recording] {
        log.recordings.filter { r in
            guard r.source != "sample", r.source != "demo" else { return false }
            let overlap = min(end, r.end).timeIntervalSince(max(start, r.start))
            let shorter = min(end.timeIntervalSince(start), r.end.timeIntervalSince(r.start))
            return shorter > 0 && overlap / shorter >= 0.5
        }
    }

    /// A day that is already here, e.g. from Apple Health, takes on the runs and lifts from a Slopes file for the
    /// same outing, so its counts match the Slopes logbook. Returns false when there was nothing to improve.
    @MainActor
    private func applyBoundaries(_ day: ParsedDay, to existing: [Recording]) -> Bool {
        guard !day.boundaries.isEmpty, var rec = existing.first(where: { $0.segmentSource == nil }) else { return false }
        let pts = log.points(for: rec.id)
        let map = resorts.resort(rec.resortID).flatMap { resorts.cachedMap($0.id) }
        let kept = Segmenter().segments(for: pts, actions: day.boundaries, map: map)
        guard kept.contains(where: { $0.kind == .run }) else { return false }
        rec.segments = kept
        rec.segmentSource = "slopes"
        rec.recordedTotals = day.slopes?.totals
        restat(&rec, points: pts)
        log.update(rec)
        let id = rec.id
        if rec.healthWorkoutID != nil { Task { @MainActor in await saveToHealth(id, ask: false, force: true) } }
        return true
    }

    /// Imports files and folders: timed tracks become days, everything else goes to the library. Reading and run
    /// detection happen off the main thread, and a day that is already in the logbook is skipped, so importing the
    /// same files twice, or importing files for days that already came from Apple Health, adds nothing.
    @MainActor
    func importFiles(_ urls: [URL]) async -> ImportSummary {
        var summary = ImportSummary()
        guard importProgress == nil else { return summary }
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        importProgress = (0, max(1, urls.count))
        defer { importProgress = nil }
        let files = await Task.detached { FileImport.expand(urls) }.value
        var added: [UUID] = []
        var slopes: [SlopesFile] = []
        for (i, url) in files.enumerated() {
            importProgress = (i, files.count)
            let parsed = await Task.detached(priority: .userInitiated) { () -> [ParsedFile] in
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [ParsedFile(label: url.lastPathComponent, error: "it could not be opened")] }
                return FileImport.parse(data, name: url.lastPathComponent)
            }.value
            for file in parsed { added += await store(file, into: &summary, holding: &slopes) }
        }
        // Slopes writes one file per stretch of recording, so a day can be spread over several. They are joined
        // only now, once every file has been read.
        let held = slopes
        let joined = await Task.detached(priority: .userInitiated) { () -> (days: [ParsedDay], repeats: Int) in
            let j = SlopesFile.joined(held)
            return (j.days.map { ParsedDay(slopes: $0) }, j.repeats)
        }.value
        summary.duplicates += joined.repeats
        for day in joined.days {
            let pieces = day.slopes?.pieces ?? 1
            if pieces > 1 { summary.joinedFiles += pieces; summary.joinedDays += 1 }
            added += await store(day, label: day.title ?? "Slopes", fallbackTitle: nil, into: &summary)
        }
        importProgress = (files.count, max(1, files.count))
        if urls.isEmpty || files.isEmpty { summary.failures.append("No GPX, KML or Slopes files were found there.") }
        nameUnknownResorts(added)
        return summary
    }

    /// Stores what one file held. Slopes backups for days that are not here yet are set aside in `slopes`
    /// instead, so that the parts of one day can be joined before the day is stored.
    @MainActor
    private func store(_ file: ParsedFile, into summary: inout ImportSummary, holding slopes: inout [SlopesFile]) async -> [UUID] {
        if let error = file.error { summary.failures.append("\(file.label): \(error)"); return [] }
        var added: [UUID] = []
        let baseName = (file.label as NSString).deletingPathExtension
        for day in file.days where day.points.count > 10 {
            let pts = day.points
            let existing = days(overlapping: pts[0].date, pts[pts.count - 1].date)
            if !existing.isEmpty {
                if applyBoundaries(day, to: existing) { summary.upgraded += 1 } else { summary.duplicates += 1 }
                continue
            }
            if let slopesFile = day.slopes { slopes.append(slopesFile); continue }
            added += await store(day, label: file.label, fallbackTitle: file.extras?.name ?? baseName, into: &summary)
        }
        if let extras = file.extras {
            let got = library.add(extras, collectionName: extras.name ?? baseName)
            summary.routes += got.routes
            summary.pins += got.pins
            summary.duplicates += extras.routes.count + extras.waypoints.count - got.routes - got.pins
        }
        return added
    }

    /// Adds one day to the logbook, unless a day already here covers it.
    @MainActor
    private func store(_ day: ParsedDay, label: String, fallbackTitle: String?, into summary: inout ImportSummary) async -> [UUID] {
        let pts = day.points
        guard pts.count > 10 else { return [] }
        // A joined day is checked part by part: the hours between its parts, when nothing was recording, are not its own.
        let whole = pts[0].t...pts[pts.count - 1].t
        let parts = day.slopes.map { $0.parts.isEmpty ? [whole] : $0.parts } ?? [whole]
        let taken = parts.contains { !days(overlapping: Date(timeIntervalSinceReferenceDate: $0.lowerBound), Date(timeIntervalSinceReferenceDate: $0.upperBound)).isEmpty }
        if taken { summary.duplicates += 1; return [] }
        let resort = resorts.nearest(to: pts[0].coord)
        let map = resort.flatMap { resorts.cachedMap($0.id) }
        let sport = day.sport ?? settings.sport, weight = settings.profile.weightKg
        var rec = await Task.detached(priority: .userInitiated) { () -> Recording in
            var r = Segmenter().recording(from: pts, sport: sport, resortID: resort?.id, resortName: resort?.name, map: map, source: "imported", weightKg: weight)
            if !day.boundaries.isEmpty {
                let kept = Segmenter().segments(for: pts, actions: day.boundaries, map: map)
                // Only trust the file's boundaries, and with them its figures, when they actually land on the track.
                if kept.contains(where: { $0.kind == .run }) {
                    r.segments = kept
                    r.segmentSource = "slopes"
                    r.recordedTotals = day.slopes?.totals
                }
            }
            return r
        }.value
        if resort == nil { rec.title = day.title ?? fallbackTitle ?? (label as NSString).deletingPathExtension }
        if rec.stats.avgHR != nil { rec.heartSource = "file" }
        restat(&rec, points: pts)
        log.add(rec, points: pts)
        summary.days += 1
        if rec.segmentSource == "slopes" {
            summary.slopesDays += 1
            if day.ownRuns == rec.stats.runs { summary.slopesAgree += 1 }
        }
        let id = rec.id
        Task { @MainActor in await pullVitals(id) }
        nameRunsLater(id, resort: resort)
        return [id]
    }

    /// Days skied somewhere the built-in catalogue does not cover get their ski area looked up in OpenStreetMap,
    /// one query per place, so their runs and lifts can be named too. Fails quietly when offline.
    private func nameUnknownResorts(_ ids: [UUID]) {
        let unknown = ids.compactMap { day($0) }.filter { $0.resortID == nil }
        guard !unknown.isEmpty else { return }
        Task { @MainActor in
            var places: [(center: Coord, ids: [UUID])] = []
            for rec in unknown {
                guard let c = rec.outline.first ?? rec.bounds?.center else { continue }
                if let i = places.firstIndex(where: { Geo.distance($0.center, c) < 10_000 }) { places[i].ids.append(rec.id) } else { places.append((c, [rec.id])) }
            }
            for place in places {
                let known = resorts.nearest(to: place.center)
                let found: Resort?
                if let known { found = known } else { found = (try? await resorts.search(near: place.center, radiusKm: 12))?.first }
                guard let resort = found else { continue }
                resorts.addCustom(resort)
                for id in place.ids {
                    guard var rec = day(id), rec.resortID == nil else { continue }
                    rec.resortID = resort.id
                    rec.resortName = resort.name
                    log.update(rec)
                    if let map = try? await resorts.map(for: resort) { rematch(id, map: map) }
                }
            }
        }
    }
}
