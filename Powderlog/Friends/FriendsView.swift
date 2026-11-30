import MapKit
import SwiftUI

struct FriendsView: View {
    @Environment(AppModel.self) private var model
    @State private var stat: LeaderboardStat = .vertical
    @State private var friends: [Friend] = []

    private var u: Units { model.units }
    private var season: Season { Season(containing: Date()) }

    private var entries: [LeaderboardEntry] {
        var people = friends.map { (id: $0.id, name: $0.name, isMe: false, totals: $0.totals) }
        people.append((id: "me", name: model.settings.name, isMe: true, totals: Totals(model.log.recordings(in: season))))
        return Leaderboard.rank(people, by: stat)
    }

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.friendsService.isSimulated {
                        Card {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("These friends are placeholders").font(.subheadline.weight(.semibold))
                                    Text("Real friends, invites and live locations need accounts and a server, which this build does not have. Your row comes from your own logbook, including any sample days you loaded.")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: "person.crop.circle.badge.questionmark").foregroundStyle(Theme.dusk) }
                        }
                    }

                    SectionTitle("Leaderboard", trailing: "Season \(season.label)")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(LeaderboardStat.allCases) { s in
                                Button { stat = s } label: {
                                    Text(s.label).font(.subheadline.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 7)
                                        .background(stat == s ? AnyShapeStyle(Theme.glow) : AnyShapeStyle(Theme.card), in: Capsule())
                                        .foregroundStyle(stat == s ? .white : .primary)
                                }
                            }
                        }
                    }
                    VStack(spacing: 0) {
                        let top = max(1, entries.first?.value ?? 1)
                        ForEach(entries) { e in
                            HStack(spacing: 12) {
                                Text("\(e.rank)").font(.headline.monospacedDigit()).frame(width: 26).foregroundStyle(e.rank == 1 ? Theme.accent : .secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(e.name).font(.subheadline.weight(e.isMe ? .bold : .medium))
                                        if e.isMe { Text("YOU").font(.system(size: 8, weight: .heavy)).padding(.horizontal, 4).padding(.vertical, 1.5).background(Theme.accent, in: Capsule()).foregroundStyle(.white) }
                                        Spacer()
                                        Text(format(e.value)).font(.subheadline.weight(.semibold)).monospacedDigit()
                                    }
                                    GeometryReader { g in
                                        Capsule().fill(e.isMe ? AnyShapeStyle(Theme.glow) : AnyShapeStyle(Theme.ice.opacity(0.6))).frame(width: max(4, g.size.width * e.value / top))
                                    }
                                    .frame(height: 5)
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            if e.id != entries.last?.id { Divider().padding(.leading, 50) }
                        }
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                    SectionTitle("On the hill")
                    let map = model.resorts.bundledDemoMap()
                    NavigationLink { TrailMapView(resort: model.resorts.demoResort, map: map, threeD: false) } label: {
                        Map(initialPosition: TrackLines.region(for: map.bounds, pad: 0.1).map { .region($0) } ?? .automatic, interactionModes: []) {
                            ForEach(map.lifts) { l in MapPolyline(coordinates: l.coords.map(\.cl)).stroke(Color.gray.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])) }
                            ForEach(friends.filter { $0.position != nil }) { f in
                                Annotation(f.name, coordinate: f.position!.cl) {
                                    Text(String(f.name.prefix(1))).font(.caption.weight(.bold)).foregroundStyle(.white).frame(width: 26, height: 26)
                                        .background(Theme.heat(Double(f.color) / 5), in: Circle()).overlay(Circle().stroke(.white, lineWidth: 2))
                                }
                            }
                        }
                        .mapStyle(.standard(elevation: .realistic, emphasis: .muted))
                        .frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).allowsHitTesting(false)
                    }
                    VStack(spacing: 0) {
                        ForEach(friends.filter { $0.activity != nil }) { f in
                            HStack(spacing: 10) {
                                Text(String(f.name.prefix(1))).font(.caption.weight(.bold)).foregroundStyle(.white).frame(width: 28, height: 28).background(Theme.heat(Double(f.color) / 5), in: Circle())
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(f.name).font(.subheadline.weight(.semibold))
                                    Text(f.activity ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                        }
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                    Card {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("Share my location with friends while recording", isOn: $settings.shareLocation).font(.subheadline)
                            Text("Saved as a preference only. Nothing is sent anywhere until a server exists.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.page)
            .navigationTitle("Friends")
            .task { friends = await model.friendsService.friends(on: model.resorts.bundledDemoMap()) }
        }
    }

    private func format(_ v: Double) -> String {
        switch stat {
        case .vertical, .tallestRun, .bestDay: u.heightText(v)
        case .distance: u.distanceText(v)
        case .days, .runs: "\(Int(v))"
        case .topSpeed: u.speedText(v)
        case .runTime: Units.duration(v)
        }
    }
}
