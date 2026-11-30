import SwiftUI

enum Theme {
    static let accent = Color(red: 0.98, green: 0.42, blue: 0.30)
    static let ice = Color(red: 0.33, green: 0.72, blue: 0.95)
    static let pine = Color(red: 0.18, green: 0.62, blue: 0.47)
    static let dusk = Color(red: 0.45, green: 0.38, blue: 0.85)
    static let run = Color(red: 0.20, green: 0.58, blue: 0.98)
    static let lift = Color(red: 0.62, green: 0.64, blue: 0.70)
    static let card = Color(.secondarySystemGroupedBackground)
    static let page = Color(.systemGroupedBackground)

    static let glow = LinearGradient(colors: [Color(red: 1.0, green: 0.55, blue: 0.30), Color(red: 0.93, green: 0.28, blue: 0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let night = LinearGradient(colors: [Color(red: 0.07, green: 0.10, blue: 0.20), Color(red: 0.16, green: 0.14, blue: 0.33)], startPoint: .top, endPoint: .bottom)

    static func color(_ d: Difficulty?) -> Color {
        switch d {
        case .novice, .easy: Color(red: 0.20, green: 0.70, blue: 0.35)
        case .intermediate: Color(red: 0.16, green: 0.47, blue: 0.95)
        // Black diamond: black on light backgrounds, white on dark, so it never vanishes.
        case .advanced: Color.primary
        case .expert, .freeride: Color(red: 0.85, green: 0.20, blue: 0.20)
        case .unknown, nil: Color.gray
        }
    }

    /// Trail colour for drawing on a map. Map overlays do not pick up the adaptive primary colour, and
    /// satellite imagery and the dark map are both dark, so black diamonds are drawn white on those.
    static func mapColor(_ d: Difficulty?, darkBackground: Bool) -> Color {
        d == .advanced ? (darkBackground ? .white : Color(red: 0.12, green: 0.12, blue: 0.14)) : color(d)
    }

    static func color(_ k: SegmentKind) -> Color {
        switch k {
        case .run: run
        case .lift: lift
        case .idle: Color.gray.opacity(0.4)
        }
    }

    /// Blue → green → yellow → red for a 0…1 fraction.
    static func heat(_ f: Double) -> Color {
        Color(hue: (1 - max(0, min(1, f))) * 0.62, saturation: 0.85, brightness: 0.95)
    }

    static func slope(_ degrees: Double) -> Color {
        switch RouteProfile.band(degrees) {
        case 0: Color.green.opacity(0.0)
        case 1: Color.green
        case 2: Color.yellow
        case 3: Color.orange
        case 4: Color.red
        default: Color.purple
        }
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct StatTile: View {
    var label: String
    var value: String
    var unit: String = ""
    var icon: String?
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.caption2).foregroundStyle(tint == .primary ? Color.secondary : tint) }
                Text(label.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(.title2, design: .rounded).weight(.bold)).foregroundStyle(tint).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                if !unit.isEmpty { Text(unit).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct DifficultyBadge: View {
    var difficulty: Difficulty?
    var size: CGFloat = 12

    var body: some View {
        Group {
            switch difficulty {
            case .novice, .easy: Circle()
            case .intermediate: RoundedRectangle(cornerRadius: 2)
            case .advanced, .expert, .freeride: Image(systemName: "diamond.fill").resizable()
            case .unknown, nil: Circle().strokeBorder(lineWidth: 1.5)
            }
        }
        .foregroundStyle(Theme.color(difficulty))
        .frame(width: size, height: size)
        .overlay {
            if difficulty == .advanced { Image(systemName: "diamond").resizable().foregroundStyle(Color(.systemBackground).opacity(0.35)).frame(width: size, height: size) }
        }
        .accessibilityLabel(difficulty?.label ?? "Unrated")
    }
}

struct SectionTitle: View {
    var text: String
    var trailing: String?
    init(_ text: String, trailing: String? = nil) { self.text = text; self.trailing = trailing }
    var body: some View {
        HStack {
            Text(text).font(.title3.weight(.bold))
            Spacer()
            if let trailing { Text(trailing).font(.subheadline).foregroundStyle(.secondary) }
        }
        .padding(.top, 6)
    }
}

struct PremiumBadge: View {
    var tier: Tier
    var body: some View {
        Text(tier == .explore ? "PEAK" : "PLUS")
            .font(.system(size: 9, weight: .heavy))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(tier == .explore ? AnyShapeStyle(Theme.dusk) : AnyShapeStyle(Theme.glow), in: Capsule())
            .foregroundStyle(.white)
    }
}

/// A thumbnail of a track outline, scaled to fit.
struct OutlineShape: Shape {
    var coords: [Coord]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard coords.count > 1, let b = Geo.bounds(coords) else { return p }
        let o = Coord(lat: b.minLat, lon: b.minLon)
        let far = Geo.local(Coord(lat: b.maxLat, lon: b.maxLon), origin: o)
        let w = max(far.x, 1), h = max(far.y, 1)
        let scale = min(rect.width / w, rect.height / h)
        let dx = (rect.width - w * scale) / 2, dy = (rect.height - h * scale) / 2
        for (i, c) in coords.enumerated() {
            let l = Geo.local(c, origin: o)
            let pt = CGPoint(x: rect.minX + dx + l.x * scale, y: rect.maxY - dy - l.y * scale)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}
