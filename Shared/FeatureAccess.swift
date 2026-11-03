import Foundation

/// PAY-001...010: product names, limits and prices belong to a later policy.
/// Basic scanning, saved scenes and HomeKit control deliberately have no gate.
enum AppFeature: String, Codable, CaseIterable, Sendable {
    case multiRoomModeling, advancedAIReconstruction, advancedArtisticControls
    case premiumMaterials, multiHomeModels, macOSCompanion
}

protocol FeatureAccessProviding: Sendable {
    func canAccess(_ feature: AppFeature) -> Bool
}

struct AllowAllFeatureAccess: FeatureAccessProviding {
    func canAccess(_ feature: AppFeature) -> Bool { true }
}

enum FeatureAccessError: LocalizedError, Equatable {
    case unavailable(AppFeature)
    var errorDescription: String? {
        "当前策略未开放此高级操作；已有模型和基础家庭控制仍可使用。"
    }
}

extension FeatureAccessProviding {
    func require(_ feature: AppFeature) throws {
        guard canAccess(feature) else { throw FeatureAccessError.unavailable(feature) }
    }
}

enum SubscriptionTier: String, Codable, Sendable { case free, pro, unknown }
struct EntitlementSnapshot: Equatable, Sendable {
    enum Source: Equatable, Sendable { case development, verifiedStore }
    let tier: SubscriptionTier
    let source: Source
    let checkedAt: Date
    let expiresAt: Date?
}

protocol EntitlementProviding: Sendable {
    func refreshEntitlements() async throws -> EntitlementSnapshot
}

/// All-access is a development policy, not a fabricated verified Pro purchase.
struct DevelopmentEntitlementProvider: EntitlementProviding {
    func refreshEntitlements() async throws -> EntitlementSnapshot {
        .init(tier: .unknown, source: .development, checkedAt: Date(), expiresAt: nil)
    }
}

/// Reserved StoreKit adapter contract. No fake purchases or product IDs.
protocol SubscriptionProviding: EntitlementProviding {
    func purchase(productID: String) async throws -> EntitlementSnapshot
    func restorePurchases() async throws -> EntitlementSnapshot
}

/// Production policy must be supplied explicitly at the composition root.
/// Entitlement refresh never sits in the HomeKit or local scene loading path.
struct AppServices: Sendable {
    let featureAccess: any FeatureAccessProviding
    let entitlements: any EntitlementProviding
    static let development = AppServices(featureAccess: AllowAllFeatureAccess(),
                                         entitlements: DevelopmentEntitlementProvider())
}
