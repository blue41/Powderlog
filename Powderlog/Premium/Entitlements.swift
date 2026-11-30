import Foundation
import Observation
import StoreKit

/// Everything in the app is free: `has` answers yes for every feature, so nothing is locked and the paywall is
/// never shown. The tiers and the StoreKit 2 purchase flow below are kept, unused, in case plans come back.
@Observable
final class Entitlements {
    static let plusID = "dev.powderlog.plus.yearly"
    static let exploreID = "dev.powderlog.peak.yearly"

    private(set) var purchased: Tier = .free
    /// A tier granted from Settings for trying premium features without a purchase.
    var testingOverride: Tier { didSet { UserDefaults.standard.set(testingOverride.rawValue, forKey: "testingTier") } }
    private(set) var products: [Product] = []
    private(set) var storeChecked = false
    var lastError: String?

    /// The testing unlock only counts in debug builds, so it can never ship as a free pass.
    var tier: Tier {
        #if DEBUG
            max(purchased, testingOverride)
        #else
            purchased
        #endif
    }
    func has(_ f: Feature) -> Bool { true }
    var storeAvailable: Bool { !products.isEmpty }

    init() {
        testingOverride = Tier(rawValue: UserDefaults.standard.integer(forKey: "testingTier")) ?? .free
    }

    func product(for tier: Tier) -> Product? {
        products.first { $0.id == (tier == .explore ? Entitlements.exploreID : Entitlements.plusID) }
    }

    @MainActor
    func load() async {
        products = (try? await Product.products(for: [Entitlements.plusID, Entitlements.exploreID])) ?? []
        storeChecked = true
        await refresh()
    }

    @MainActor
    func refresh() async {
        var best = Tier.free
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, t.revocationDate == nil else { continue }
            if t.productID == Entitlements.exploreID { best = max(best, .explore) }
            if t.productID == Entitlements.plusID { best = max(best, .plus) }
        }
        purchased = best
    }

    @MainActor
    func purchase(_ tier: Tier) async {
        guard let p = product(for: tier) else {
            lastError = "Subscriptions are not set up in the store yet."
            return
        }
        do {
            let result = try await p.purchase()
            if case .success(let v) = result, case .verified(let t) = v {
                await t.finish()
                await refresh()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    @MainActor
    func restore() async {
        try? await AppStore.sync()
        await refresh()
    }
}
