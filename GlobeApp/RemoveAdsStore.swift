import Foundation
import StoreKit

/// Remove Ads one-time purchase (Andy 2026-12-08: $0.99, easier
/// for kids to convince parents). StoreKit 2 non-consumable.
/// Entitlement comes only from verified StoreKit transactions —
/// never faked. The persisted flag is a launch-time cache so the
/// banner does not flash for purchasers; it is reconciled against
/// `Transaction.currentEntitlements` on every launch/restore.
@MainActor
final class RemoveAdsStore: ObservableObject {
    static let productID = "app.globe.fidget.removeads"

    @Published private(set) var product: Product?
    @Published private(set) var isPurchased: Bool
    @Published private(set) var isWorking = false
    @Published var statusMessage: String?

    private var updatesTask: Task<Void, Never>?

    init() {
        isPurchased = UserDefaults.standard.bool(
            forKey: "removeAdsPurchased")
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                await self?.handle(update)
            }
        }
        Task { await refresh() }
    }

    deinit { updatesTask?.cancel() }

    var displayPrice: String { product?.displayPrice ?? "$0.99" }

    func refresh() async {
        await loadProduct()
        await refreshEntitlement()
    }

    func loadProduct() async {
        do {
            product = try await Product.products(
                for: [Self.productID]).first
            if product == nil {
                statusMessage =
                    "Remove Ads is not available yet. Please try again later."
            }
        } catch {
            statusMessage =
                "Could not load Remove Ads. Check your connection and try again."
        }
    }

    func refreshEntitlement() async {
        var entitled = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.productID == Self.productID,
               transaction.revocationDate == nil {
                entitled = true
            }
        }
        setPurchased(entitled)
    }

    func purchase() async {
        guard !isPurchased, !isWorking else { return }
        if product == nil { await loadProduct() }
        guard let product else { return }
        isWorking = true
        statusMessage = nil
        defer { isWorking = false }
        do {
            switch try await product.purchase() {
            case .success(let result):
                await handle(result)
                if isPurchased {
                    statusMessage = "Ads removed. Thank you!"
                }
            case .pending:
                statusMessage =
                    "Purchase pending approval. Ads will be removed once it completes."
            case .userCancelled:
                statusMessage = "Purchase cancelled."
            @unknown default:
                statusMessage = "Purchase did not complete."
            }
        } catch {
            statusMessage = "Purchase failed. Please try again."
        }
    }

    func restore() async {
        guard !isWorking else { return }
        isWorking = true
        statusMessage = nil
        defer { isWorking = false }
        do {
            try await AppStore.sync()
            await refreshEntitlement()
            statusMessage = isPurchased
                ? "Purchase restored. Ads removed."
                : "No Remove Ads purchase found for this Apple Account."
        } catch {
            statusMessage = "Restore failed. Please try again."
        }
    }

    private func handle(_ result: VerificationResult<Transaction>) async {
        switch result {
        case .verified(let transaction):
            if transaction.productID == Self.productID {
                setPurchased(transaction.revocationDate == nil)
            }
            await transaction.finish()
        case .unverified:
            statusMessage = "Purchase could not be verified."
        }
    }

    private func setPurchased(_ value: Bool) {
        isPurchased = value
        UserDefaults.standard.set(value, forKey: "removeAdsPurchased")
    }
}
