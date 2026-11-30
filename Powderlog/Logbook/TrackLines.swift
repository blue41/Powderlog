import MapKit
import SwiftUI

/// A stretch of track drawn in one colour.
struct ColoredLine: Identifiable {
    var id: Int
    var coords: [CLLocationCoordinate2D]
    var color: Color
    var width: CGFloat = 3.5
}

enum TrackColoring: String, CaseIterable, Identifiable {
    case speed, kind, altitude
    var id: String { rawValue }
    var label: String {
        switch self {
        case .speed: "Speed"
        case .kind: "Runs & lifts"
        case .altitude: "Altitude"
        }
    }
}

enum TrackLines {
    /// Breaks a track into coloured polylines. Points are thinned so even a long day stays light to draw.
    static func build(points: [TrackPoint], segments: [Segment], coloring: TrackColoring, range: ClosedRange<Int>? = nil, maxPoints: Int = 1800) -> [ColoredLine] {
        guard points.count > 1 else { return [] }
        let lo = range?.lowerBound ?? 0, hi = min(points.count - 1, range?.upperBound ?? points.count - 1)
        guard hi > lo else { return [] }
        let step = max(1, (hi - lo) / maxPoints)
        var kindAt = [SegmentKind](repeating: .idle, count: points.count)
        for s in segments { for i in s.start...min(s.end, points.count - 1) { kindAt[i] = s.kind } }
        let speeds = Segmenter.smooth(Segmenter.speeds(points), times: points.map(\.t), halfWidth: 3)
        let top = max(1, segments.filter { $0.kind == .run }.map(\.stats.topSpeed).max() ?? (speeds[lo...hi].max() ?? 1))
        let alts = points[lo...hi].map(\.alt)
        let minAlt = alts.min() ?? 0, maxAlt = max((alts.max() ?? 1), minAlt + 1)

        func bucket(_ i: Int) -> Int {
            switch coloring {
            case .kind: return kindAt[i] == .run ? 1 : kindAt[i] == .lift ? 2 : 0
            case .speed: return kindAt[i] == .run ? 10 + min(7, Int(speeds[i] / top * 8)) : kindAt[i] == .lift ? 2 : 0
            case .altitude: return 10 + min(7, Int((points[i].alt - minAlt) / (maxAlt - minAlt) * 8))
            }
        }
        func color(_ b: Int) -> Color {
            switch b {
            case 0: return Color.gray.opacity(0.55)
            case 1: return Theme.run
            case 2: return Theme.lift
            default: return Theme.heat(Double(b - 10) / 7)
            }
        }

        var out: [ColoredLine] = []
        var current: [CLLocationCoordinate2D] = [points[lo].coord.cl]
        var currentBucket = bucket(lo)
        var i = lo + step
        while i <= hi {
            let b = bucket(i)
            current.append(points[i].coord.cl)
            if b != currentBucket {
                out.append(ColoredLine(id: out.count, coords: current, color: color(currentBucket), width: currentBucket == 2 || currentBucket == 0 ? 2.5 : 3.5))
                current = [points[i].coord.cl]
                currentBucket = b
            }
            i += step
        }
        if current.count > 1 { out.append(ColoredLine(id: out.count, coords: current, color: color(currentBucket), width: currentBucket == 2 || currentBucket == 0 ? 2.5 : 3.5)) }
        return out
    }

    static func region(for bounds: Geo.Bounds?, pad: Double = 0.18) -> MKCoordinateRegion? {
        guard let b = bounds?.padded(pad) else { return nil }
        return MKCoordinateRegion(
            center: b.center.cl, span: MKCoordinateSpan(latitudeDelta: max(0.002, b.maxLat - b.minLat), longitudeDelta: max(0.002, b.maxLon - b.minLon)))
    }
}

/// A sample of the track at regular spacing, for charts.
struct ChartSample: Identifiable {
    var id: Int
    var minutes: Double
    var alt: Double
    var speed: Double
    var hr: Double?
    var kind: SegmentKind
}

enum ChartData {
    static func samples(points: [TrackPoint], segments: [Segment], range: ClosedRange<Int>? = nil, target: Int = 280) -> [ChartSample] {
        guard points.count > 1 else { return [] }
        let lo = range?.lowerBound ?? 0, hi = min(points.count - 1, range?.upperBound ?? points.count - 1)
        guard hi > lo else { return [] }
        let step = max(1, (hi - lo) / target)
        let speeds = Segmenter.smooth(Segmenter.speeds(points), times: points.map(\.t), halfWidth: 4)
        var kindAt = [SegmentKind](repeating: .idle, count: points.count)
        for s in segments { for i in s.start...min(s.end, points.count - 1) { kindAt[i] = s.kind } }
        let t0 = points[lo].t
        return stride(from: lo, through: hi, by: step).map { i in
            ChartSample(id: i, minutes: (points[i].t - t0) / 60, alt: points[i].alt, speed: speeds[i], hr: points[i].hr, kind: kindAt[i])
        }
    }
}
