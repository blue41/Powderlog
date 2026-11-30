import Charts
import SwiftUI

struct LogbookView: View {
    @Environment(AppModel.self) private var model
    @State private var scope = 0
    @State private var season: Season?
    @State private var showSettings = false
    @State private var importing = false

    private var u: Units { model.units }
    private var seasons: [Season] { model.log.seasons }
    private var current: Season { season ?? seasons.first ?? Season(containing: Date()) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.log.recordings.isEmpty {
                        empty
                    } else {
                        Picker("Scope", selection: $scope) { Text("Season").tag(0); Text("Lifetime").tag(1) }.pickerStyle(.segmented)
                        if scope == 0 { seasonBody } else { lifetimeBody }
                    }
                }
                .padding(16)
            }
            .background(Theme.page)
            .navigationTitle("Logbook")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { importing = true } label: { Image(systemName: "square.and.arrow.down") }.accessibilityLabel("Import days")
                }
                ToolbarItem(placement: .topBarTrailing) { Button { showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings") }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $importing) { ImportView() }
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Your logbook is empty", systemImage: "book.closed")
        } description: {
            Text("Record a day, bring your history in from Slopes or another tracker, or load a sample season to look around.")
        } actions: {
            Button("Load sample season") { Task { await model.seedSampleSeason() } }.buttonStyle(.borderedProminent).disabled(model.seeding)
            Button("Import your history") { importing = true }
        }
        .padding(.top, 60)
    }

    // MARK: Season

    @ViewBuilder
    private var seasonBody: some View {
        let recs = model.log.recordings(in: current)
        let totals = Totals(recs)
        let previous = Season(startYear: current.startYear - 1)
        let prevRecs = model.log.recordings(in: previous)
        let prevTotals = Totals(prevRecs)

        HStack {
            Menu {
                ForEach(seasons) { s in Button("Season \(s.label)") { season = s } }
            } label: {
                HStack(spacing: 4) { Text("Season \(current.label)").font(.title2.weight(.bold)); Image(systemName: "chevron.down").font(.footnote.weight(.bold)) }
            }
            .foregroundStyle(.primary)
            Spacer()
            Text("\(totals.days) day\(totals.days == 1 ? "" : "s")").font(.subheadline).foregroundStyle(.secondary)
        }

        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(u.height(totals.vertical)).font(.system(size: 44, weight: .heavy, design: .rounded)).monospacedDigit()
                Text("\(u.heightUnit) vertical").font(.headline).opacity(0.8)
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 14) {
                hero("Runs", "\(totals.runs)")
                hero("Distance", u.distanceText(totals.distance))
                hero("Top speed", u.speedText(totals.topSpeed))
                hero("On snow", Units.duration(totals.runTime))
                hero("Per day", u.heightText(totals.avgVerticalPerDay))
                hero("Energy", "\(Units.grouped(totals.calories)) kcal")
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.night, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

        if prevTotals.days > 0 {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Against \(previous.label)").font(.headline)
                    Text("Per-day averages, so a season that is still in progress compares fairly.").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        compare("Vertical / day", totals.avgVerticalPerDay, prevTotals.avgVerticalPerDay)
                        compare("Runs / day", totals.avgRunsPerDay, prevTotals.avgRunsPerDay)
                        compare("Top speed", totals.topSpeed, prevTotals.topSpeed)
                    }
                    let a = SeasonMath.cumulativeVertical(recs, season: current), b = SeasonMath.cumulativeVertical(prevRecs, season: previous)
                    Chart {
                        ForEach(Array(b.enumerated()), id: \.offset) { _, p in
                            LineMark(x: .value("Day", p.day), y: .value("Vertical", u.heightValue(p.vertical)), series: .value("Season", previous.label))
                                .foregroundStyle(Color.gray.opacity(0.6)).interpolationMethod(.stepEnd)
                        }
                        ForEach(Array(a.enumerated()), id: \.offset) { _, p in
                            LineMark(x: .value("Day", p.day), y: .value("Vertical", u.heightValue(p.vertical)), series: .value("Season", current.label))
                                .foregroundStyle(Theme.accent).interpolationMethod(.stepEnd).lineStyle(StrokeStyle(lineWidth: 2.5))
                            PointMark(x: .value("Day", p.day), y: .value("Vertical", u.heightValue(p.vertical))).foregroundStyle(Theme.accent).symbolSize(28)
                        }
                    }
                    .chartXAxisLabel("Days since 1 November")
                    .frame(height: 150)
                    HStack(spacing: 14) {
                        Label(current.label, systemImage: "circle.fill").foregroundStyle(Theme.accent)
                        Label(previous.label, systemImage: "circle.fill").foregroundStyle(.gray)
                    }
                    .font(.caption).labelStyle(.titleAndIcon)
                }
            }
        }

        if recs.count > 1 {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Vertical by day").font(.headline)
                    Chart(recs.sorted { $0.start < $1.start }) { r in
                        BarMark(x: .value("Day", r.start, unit: .day), y: .value("Vertical", u.heightValue(r.stats.vertical)), width: .fixed(10))
                            .foregroundStyle(Theme.glow).cornerRadius(4)
                    }
                    .frame(height: 130)
                }
            }
        }

        heart(recs)

        records(recs)

        SectionTitle("Days")
        ForEach(recs) { r in
            NavigationLink { DayDetailView(recordingID: r.id) } label: { DayRow(recording: r) }
                .buttonStyle(.plain)
                .contextMenu { Button(role: .destructive) { model.deleteDays([r]) } label: { Label("Delete", systemImage: "trash") } }
        }
    }

    /// Season heart-rate summary, from days that have heart rate.
    @ViewBuilder
    private func heart(_ recs: [Recording]) -> some View {
        let withHeart = recs.filter { $0.zoneSeconds != nil && $0.stats.avgHR != nil }
        if !withHeart.isEmpty {
            let zones = (0..<5).map { z in withHeart.reduce(0.0) { $0 + (($1.zoneSeconds?.count ?? 0) > z ? $1.zoneSeconds![z] : 0) } }
            let time = withHeart.reduce(0.0) { $0 + $1.stats.totalTime }
            let avg = time > 0 ? withHeart.reduce(0.0) { $0 + ($1.stats.avgHR ?? 0) * $1.stats.totalTime } / time : 0
            let peak = withHeart.compactMap(\.stats.maxHR).max() ?? 0
            let measured = recs.filter { $0.energySource == .health }.count
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Heart", systemImage: "heart.fill").font(.headline).foregroundStyle(.pink)
                        Spacer()
                        Text("avg \(Int(avg)) · peak \(Int(peak)) bpm").font(.caption).foregroundStyle(.secondary)
                    }
                    HeartZonesView(seconds: zones, maxHR: model.settings.profile.maxHR)
                    Text("\(withHeart.count) of \(recs.count) day\(recs.count == 1 ? "" : "s") with heart rate\(measured > 0 ? " · energy measured on \(measured)" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func hero(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(.caption2.weight(.semibold)).opacity(0.65)
            Text(value).font(.system(.callout, design: .rounded).weight(.bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private func compare(_ label: String, _ now: Double, _ then: Double) -> some View {
        let change = SeasonMath.change(now, then)
        return VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            if let change {
                let flat = abs(change) < 0.005
                Label(Units.percent(change), systemImage: flat ? "equal" : change > 0 ? "arrow.up.right" : "arrow.down.right")
                    .font(.subheadline.weight(.bold)).foregroundStyle(flat ? Color.secondary : change > 0 ? Theme.pine : .red)
            } else {
                Text("–").font(.subheadline.weight(.bold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func records(_ recs: [Recording]) -> some View {
        if !recs.isEmpty {
            SectionTitle("Bests")
            let bestVert = recs.max { $0.stats.vertical < $1.stats.vertical }
            let fastest = recs.max { $0.stats.topSpeed < $1.stats.topSpeed }
            let tallest = recs.max { $0.stats.tallestRun < $1.stats.tallestRun }
            let most = recs.max { $0.stats.runs < $1.stats.runs }
            VStack(spacing: 0) {
                if let r = bestVert { best("Biggest day", u.heightText(r.stats.vertical), r, "arrow.down.right") }
                Divider().padding(.leading, 50)
                if let r = fastest { best("Fastest", u.speedText(r.stats.topSpeed), r, "gauge.with.dots.needle.67percent") }
                Divider().padding(.leading, 50)
                if let r = tallest { best("Tallest run", u.heightText(r.stats.tallestRun), r, "mountain.2") }
                Divider().padding(.leading, 50)
                if let r = most { best("Most runs", "\(r.stats.runs)", r, "figure.skiing.downhill") }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func best(_ label: String, _ value: String, _ r: Recording, _ icon: String) -> some View {
        NavigationLink { DayDetailView(recordingID: r.id) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label).font(.subheadline.weight(.semibold))
                    Text("\(r.displayName) · \(r.start.dayLabel)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(value).font(.subheadline.weight(.bold)).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Lifetime

    @ViewBuilder
    private var lifetimeBody: some View {
        let all = model.log.recordings
        let t = Totals(all)
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            StatTile(label: "Days", value: "\(t.days)", icon: "calendar")
            StatTile(label: "Seasons", value: "\(seasons.count)", icon: "snowflake")
            StatTile(label: "Vertical", value: u.height(t.vertical), unit: u.heightUnit, icon: "arrow.down.right", tint: Theme.accent)
            StatTile(label: "Distance", value: u.distance(t.distance), unit: u.distanceUnit)
            StatTile(label: "Runs", value: "\(t.runs)", icon: "figure.skiing.downhill")
            StatTile(label: "Lift rides", value: "\(t.lifts)", icon: "cablecar")
            StatTile(label: "Top speed", value: u.speed(t.topSpeed), unit: u.speedUnit)
            StatTile(label: "Highest point", value: u.height(t.maxAlt), unit: u.heightUnit, icon: "mountain.2")
            StatTile(label: "Time on snow", value: Units.duration(t.runTime))
            StatTile(label: "Time on lifts", value: Units.duration(t.liftTime))
        }
        // A sense of scale people remember better than a number.
        Card {
            Label {
                Text("That is \(String(format: "%.1f", t.vertical / 8849)) times the height of Everest, top to sea level.").font(.subheadline)
            } icon: { Image(systemName: "mountain.2.fill").foregroundStyle(Theme.dusk) }
        }
        let bySeason = SeasonMath.group(all).map { (season: $0.key, totals: Totals($0.value)) }.sorted { $0.season < $1.season }
        if bySeason.count > 0 {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Season by season").font(.headline)
                    Chart(bySeason, id: \.season) { s in
                        BarMark(x: .value("Season", s.season.label), y: .value("Vertical", u.heightValue(s.totals.vertical))).foregroundStyle(Theme.glow).cornerRadius(6)
                            .annotation(position: .top) { Text("\(s.totals.days)d").font(.caption2).foregroundStyle(.secondary) }
                    }
                    .frame(height: 150)
                }
            }
        }
        if !t.resorts.isEmpty {
            SectionTitle("Resorts ridden", trailing: "\(t.resorts.count)")
            VStack(spacing: 0) {
                ForEach(t.resorts.sorted(), id: \.self) { name in
                    let days = Totals(all.filter { $0.resortName == name })
                    HStack {
                        Image(systemName: "mountain.2").foregroundStyle(Theme.ice).frame(width: 26)
                        Text(name).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(days.days) days · \(u.heightText(days.vertical))").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 11)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        records(all)
    }
}
