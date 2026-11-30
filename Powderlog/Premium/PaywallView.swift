import SwiftUI

struct PaywallView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var feature: Feature?
    @State private var chosen: Tier = .plus
    @State private var working = false

    var body: some View {
        let ent = model.entitlements
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: feature?.icon ?? "sparkles").font(.system(size: 30, weight: .semibold)).foregroundStyle(.white)
                        Text(feature?.title ?? "Get more from every day").font(.title.weight(.bold)).foregroundStyle(.white)
                        Text(feature?.blurb ?? "Recording, stats, your logbook and trail maps stay free.").foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(22).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.night, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

                    ForEach([Tier.plus, .explore], id: \.self) { tier in
                        Button { chosen = tier } label: { plan(tier, selected: chosen == tier) }.buttonStyle(.plain)
                    }

                    Button {
                        working = true
                        Task { await ent.purchase(chosen); working = false; if ent.tier >= chosen { dismiss() } }
                    } label: {
                        Group { if working { ProgressView().tint(.white) } else { Text(ent.product(for: chosen).map { "Subscribe · \($0.displayPrice) a year" } ?? "Subscribe to \(chosen.label)") } }
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 15).background(Theme.glow, in: Capsule()).foregroundStyle(.white)
                    }
                    .disabled(working || !ent.storeAvailable)

                    if ent.storeChecked, !ent.storeAvailable {
                        Card {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("The store is not connected yet", systemImage: "wrench.and.screwdriver").font(.subheadline.weight(.semibold))
                                Text("Subscription products have not been created in App Store Connect, so nothing can be bought in this build.")
                                    .font(.footnote).foregroundStyle(.secondary)
                                #if DEBUG
                                    Button("Unlock \(chosen.label) for testing") { ent.testingOverride = chosen; dismiss() }
                                        .buttonStyle(.bordered).accessibilityIdentifier("unlockTesting")
                                #endif
                            }
                        }
                    }
                    if let e = ent.lastError { Text(e).font(.footnote).foregroundStyle(.red) }
                    Button("Restore purchases") { Task { await ent.restore() } }.font(.footnote).frame(maxWidth: .infinity)
                }
                .padding(16)
            }
            .background(Theme.page)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not now") { dismiss() } } }
            .onAppear { chosen = max(.plus, feature?.tier ?? .plus) }
        }
    }

    private func plan(_ tier: Tier, selected: Bool) -> some View {
        let features = Feature.allCases.filter { $0.tier == tier }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(tier.label).font(.title3.weight(.bold))
                PremiumBadge(tier: tier)
                Spacer()
                if let p = model.entitlements.product(for: tier) { Text(p.displayPrice).font(.subheadline.weight(.semibold)) }
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? Theme.accent : .secondary).font(.title3)
            }
            if tier == .explore { Text("Everything in Plus, and:").font(.footnote).foregroundStyle(.secondary) }
            ForEach(features) { f in
                Label { VStack(alignment: .leading, spacing: 1) { Text(f.title).font(.subheadline.weight(.medium)); Text(f.blurb).font(.caption).foregroundStyle(.secondary) } } icon: {
                    Image(systemName: f.icon).foregroundStyle(tier == .explore ? Theme.dusk : Theme.accent).frame(width: 24)
                }
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(selected ? Theme.accent : .clear, lineWidth: 2))
    }
}
