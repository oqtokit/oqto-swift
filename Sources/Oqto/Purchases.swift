import Foundation
import StoreKit

/// One verified StoreKit 2 transaction, reduced to what the `oqto_purchase` event carries.
/// Never the `appAccountToken`, which apps often set to their own user ID.
struct PurchaseRecord: Equatable, Sendable {
    var transactionID: String
    var originalTransactionID: String
    var productID: String
    var productType: String
    var purchaseDate: Date
    var price: Double?
    var currency: String?
    var quantity: Int
    var environment: String?
    var offerType: String?
    var isRevoked: Bool

    var isRenewal: Bool { productType == "auto_renewable" && transactionID != originalTransactionID }

    var properties: [String: PropertyValue] {
        var p: [String: PropertyValue] = [
            "product_id": .string(productID),
            "product_type": .string(productType),
            "quantity": .int(quantity),
            "transaction_id": .string(transactionID),
            "original_transaction_id": .string(originalTransactionID),
            "is_renewal": .bool(isRenewal),
        ]
        if let price { p["price"] = .double(price) }
        if let currency { p["currency"] = .string(currency) }
        if let environment { p["environment"] = .string(environment) }
        if let offerType { p["offer_type"] = .string(offerType) }
        return p
    }
}

/// Where transactions come from. StoreKit 2 in production; tests feed records by hand.
protocol PurchaseSource: Sendable {
    /// Every verified transaction StoreKit still lists (finished consumables only with
    /// `SKIncludeConsumableInAppPurchaseHistory` on iOS 18+).
    func all() async -> [PurchaseRecord]
    /// Transactions that arrive while the app runs: renewals, Ask to Buy approvals, other devices.
    func updates() -> AsyncStream<PurchaseRecord>
}

/// Decides which transactions are new (StoreKit 2 only).
///
/// The payment sheet runs outside the app, so the app becomes active again right after a
/// purchase; scanning `Transaction.all` then finds it within moments. Each transaction is
/// reported once. Purchases from before the SDK's first launch are never reported.
struct PurchaseTracker {
    struct Stored: Codable, Equatable {
        /// Transactions older than this predate the SDK.
        var since: Date
        /// Recently reported transaction IDs (bounded).
        var seen: [String]
    }

    static let key = "purchases"
    static let maxSeen = 500

    private let preferences: any Preferences
    private var stored: Stored?

    init(preferences: any Preferences) {
        self.preferences = preferences
        self.stored = preferences.value(Stored.self, for: Self.key)
    }

    /// The new transactions in `records`, oldest first; remembers them so they aren't reported again.
    mutating func newPurchases(in records: [PurchaseRecord], now: Date) -> [PurchaseRecord] {
        var state = stored ?? Stored(since: now, seen: [])
        let seen = Set(state.seen)
        let fresh = records
            .filter { !$0.isRevoked && $0.purchaseDate >= state.since && !seen.contains($0.transactionID) }
            .sorted { $0.purchaseDate < $1.purchaseDate }
        var unique: [PurchaseRecord] = []
        for r in fresh where !unique.contains(where: { $0.transactionID == r.transactionID }) { unique.append(r) }
        state.seen = Array((state.seen + unique.map(\.transactionID)).suffix(Self.maxSeen))
        if stored != state {
            stored = state
            preferences.setValue(state, for: Self.key)
        }
        return unique
    }
}

struct StoreKitPurchaseSource: PurchaseSource {
    func all() async -> [PurchaseRecord] {
        var records: [PurchaseRecord] = []
        for await result in Transaction.all {
            if case let .verified(transaction) = result { records.append(Self.record(transaction)) }
        }
        return records
    }

    func updates() -> AsyncStream<PurchaseRecord> {
        AsyncStream { continuation in
            let task = Task {
                for await result in Transaction.updates {
                    // Unverified transactions are ignored, like the app itself should.
                    if case let .verified(transaction) = result { continuation.yield(Self.record(transaction)) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func record(_ t: Transaction) -> PurchaseRecord {
        PurchaseRecord(
            transactionID: String(t.id),
            originalTransactionID: String(t.originalID),
            productID: t.productID,
            productType: productType(t.productType),
            purchaseDate: t.purchaseDate,
            price: t.price.map { NSDecimalNumber(decimal: $0).doubleValue },
            currency: t.currency?.identifier,
            quantity: t.purchasedQuantity,
            environment: t.environment.rawValue,
            offerType: t.offerType.map(offerType),
            isRevoked: t.revocationDate != nil
        )
    }

    static func productType(_ type: Product.ProductType) -> String {
        switch type {
        case .consumable: "consumable"
        case .nonConsumable: "non_consumable"
        case .autoRenewable: "auto_renewable"
        case .nonRenewable: "non_renewing"
        default: "other"
        }
    }

    static func offerType(_ type: Transaction.OfferType) -> String {
        switch type {
        case .introductory: "introductory"
        case .promotional: "promotional"
        case .code: "code"
        default: "other"
        }
    }
}
