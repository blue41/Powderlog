import SwiftUI

/// The picture a rider posts after a day out: the outline of their track over the headline numbers.
struct ShareCardView: View {
    var recording: Recording
    var units: Units

    var body: some View {
        let s = recording.stats
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(recording.displayName).font(.system(size: 34, weight: .heavy, design: .rounded)).lineLimit(2).minimumScaleFactor(0.6)
                    Text(recording.start.longDayLabel).font(.system(size: 16, weight: .medium)).opacity(0.75)
                }
                Spacer()
                Image(systemName: recording.sport == .snowboard ? "figure.snowboarding" : "figure.skiing.downhill").font(.system(size: 34, weight: .semibold))
            }
            OutlineShape(coords: recording.outline)
                .stroke(Theme.glow, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                .frame(maxWidth: .infinity).frame(height: 300)
                .padding(.vertical, 22)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 20) {
                stat("VERTICAL", units.height(s.vertical), units.heightUnit)
                stat("RUNS", "\(s.runs)", "")
                stat("TOP SPEED", units.speed(s.topSpeed), units.speedUnit)
                stat("DISTANCE", units.distance(s.distance), units.distanceUnit)
                stat("ON SNOW", Units.duration(s.runTime), "")
                stat("PEAK", units.height(s.maxAlt), units.heightUnit)
            }
            Spacer(minLength: 18)
            HStack {
                Text("POWDERLOG").font(.system(size: 13, weight: .heavy)).tracking(3)
                Spacer()
                Text("Season \(Season(containing: recording.start).label)").font(.system(size: 13, weight: .medium)).opacity(0.7)
            }
        }
        .padding(30)
        .frame(width: 540, height: 720)
        .foregroundStyle(.white)
        .background(Theme.night)
    }

    private func stat(_ label: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 11, weight: .bold)).tracking(1.2).opacity(0.6)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: 26, weight: .heavy, design: .rounded))
                Text(unit).font(.system(size: 13, weight: .semibold)).opacity(0.7)
            }
        }
    }
}

enum ShareCard {
    /// Renders the card to a PNG in the temporary directory.
    @MainActor
    static func render(_ rec: Recording, units: Units) -> URL? {
        let renderer = ImageRenderer(content: ShareCardView(recording: rec, units: units))
        renderer.scale = 2
        guard let data = renderer.uiImage?.pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("powderlog-\(rec.id.uuidString.prefix(8)).png")
        do { try data.write(to: url, options: .atomic); return url } catch { return nil }
    }
}
