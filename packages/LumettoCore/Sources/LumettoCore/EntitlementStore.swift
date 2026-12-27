// StoreKit 2 Pro entitlements for native Apple apps.
// Gate keys match server/entitlements.py verbatim.
import Foundation
import StoreKit

/// Feature gate keys — must stay identical to `server/entitlements.py::PRO_FEATURES`.
public enum ProFeature: String, CaseIterable, Identifiable, Codable, Sendable {
    case smartScheduling = "smart_scheduling"
    case busyMirroring = "busy_mirroring"
    case vaultIntegration = "vault_integration"
    case aiAssistant = "ai_assistant"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .smartScheduling: "Smart Scheduling"
        case .busyMirroring: "Busy Mirroring"
        case .vaultIntegration: "Markdown / Obsidian Vault"
        case .aiAssistant: "BYOK AI Assistant"
        }
    }

    public var subtitle: String {
        switch self {
        case .smartScheduling: "Organize my day & auto-schedule tasks into calendar chunks."
        case .busyMirroring: "Privacy-shield Busy blocks mirrored across calendars with zero titles."
        case .vaultIntegration: "Search, browse, pin, and draft non-destructive meeting prep notes."
        case .aiAssistant: "Bring your own OpenAI, Anthropic, Ollama, or on-device AI for meeting prep."
        }
    }

    public var icon: String {
        switch self {
        case .smartScheduling: "wand.and.stars"
        case .busyMirroring: "eye.slash"
        case .vaultIntegration: "book.closed"
        case .aiAssistant: "sparkles"
        }
    }
}

/// App Store Connect Universal Purchase product identifiers (matches ios/Lumetto.storekit).
public enum ProProductID: String, CaseIterable, Sendable {
    case monthly = "app.lumetto.pro.monthly"
    case yearly = "app.lumetto.pro.yearly"
    case lifetime = "app.lumetto.pro.lifetime"

    public static var allIDs: [String] { allCases.map(\.rawValue) }
}

/// Pure entitlement decision helper (unit-testable without StoreKit runtime).
public enum EntitlementEvaluator: Sendable {
    public static func hasFeature(
        _ feature: ProFeature,
        storeKitActiveProductIDs: Set<String>
    ) -> Bool {
        _ = feature
        return !storeKitActiveProductIDs.isEmpty
    }
}

@MainActor
public final class EntitlementStore: ObservableObject {
    public static let shared = EntitlementStore()

    public static let privacyPolicyURL = URL(string: "https://lumetto.dev/privacy/")!
    public static let termsOfUseURL = URL(string: "https://lumetto.dev/terms/")!
    public static let supportURL = URL(string: "https://lumetto.dev/support/")!
    public static let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!

    @Published public private(set) var products: [Product] = []
    @Published public private(set) var storeKitActiveProductIDs: Set<String> = []
    @Published public private(set) var isEligibleForIntroOffer = true
    @Published public private(set) var isLoadingProducts = false
    @Published public private(set) var lastProductLoadError: String?
    @Published public private(set) var missingProductIDs: [String] = []
    @Published public private(set) var isPurchasing = false
    @Published public var purchaseError: String?
    /// Non-nil presents the calm Paper/Brass Paywall Sheet focused on this feature.
    @Published public var paywallFeature: ProFeature?
    #if DEBUG
    @Published public var isDemoMode: Bool = DemoMode.isEnabled
    #endif

    private var updatesTask: Task<Void, Never>?
    private var productsLoadTask: Task<Void, Never>?
    private var started = false

    private init() {}

    public var isStoreKitPro: Bool { !storeKitActiveProductIDs.isEmpty }

    public var isTestingPro: Bool {
        #if LUMETTO_TESTING_PRO
        true
        #else
        false
        #endif
    }

    public var isDemoPro: Bool {
        #if DEBUG
        isDemoMode
        #else
        false
        #endif
    }

    public var isPro: Bool {
        isDemoPro || isTestingPro || isStoreKitPro
    }

    public var activePlanSummary: String {
        if isDemoPro {
            return "Lumetto Pro · Demo"
        }
        if storeKitActiveProductIDs.contains(ProProductID.lifetime.rawValue) {
            return "Lumetto Pro · Lifetime"
        }
        if storeKitActiveProductIDs.contains(ProProductID.yearly.rawValue) {
            return "Lumetto Pro · Yearly"
        }
        if storeKitActiveProductIDs.contains(ProProductID.monthly.rawValue) {
            return "Lumetto Pro · Monthly"
        }
        if isTestingPro {
            return "Lumetto Pro · Testing Build"
        }
        return "Lumetto Free"
    }

    public func has(_ feature: ProFeature) -> Bool {
        if isDemoPro || isTestingPro { return true }
        return EntitlementEvaluator.hasFeature(
            feature,
            storeKitActiveProductIDs: storeKitActiveProductIDs
        )
    }

    /// Returns true if unlocked; otherwise opens the Paywall Sheet and returns false.
    @discardableResult
    public func require(_ feature: ProFeature) -> Bool {
        if has(feature) { return true }
        paywallFeature = feature
        return false
    }

    public func start() {
        guard !started else { return }
        started = true
        updatesTask = Task.detached(priority: .utility) { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                await self.handleTransactionResult(result)
            }
        }
        Task {
            await loadProducts()
            await refreshStoreKitEntitlements()
        }
    }

    public func product(for id: String) -> Product? {
        products.first { $0.id == id }
    }

    public func unavailableProductMessage(for id: String) -> String {
        if let err = lastProductLoadError, !err.isEmpty {
            return "Unable to load purchase options from the App Store: \(err)"
        }
        return "App Store Connect didn't return “\(id)” yet. Check your connection, confirm your Paid Apps Agreement is active, and verify this in-app purchase is Ready to Submit in App Store Connect."
    }

    public func loadProducts(force: Bool = false) async {
        if let existing = productsLoadTask {
            await existing.value
            return
        }
        if !force && products.count == ProProductID.allIDs.count && missingProductIDs.isEmpty {
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isLoadingProducts = true
            defer {
                self.isLoadingProducts = false
                self.productsLoadTask = nil
            }
            do {
                let loaded = try await Product.products(for: ProProductID.allIDs)
                let order: [String: Int] = [
                    ProProductID.yearly.rawValue: 0,
                    ProProductID.monthly.rawValue: 1,
                    ProProductID.lifetime.rawValue: 2,
                ]
                self.products = loaded.sorted { (order[$0.id] ?? 9) < (order[$1.id] ?? 9) }
                let loadedIDs = Set(self.products.map(\.id))
                self.missingProductIDs = ProProductID.allIDs.filter { !loadedIDs.contains($0) }
                self.lastProductLoadError = nil
                if let sub = self.products.compactMap(\.subscription).first {
                    self.isEligibleForIntroOffer = await sub.isEligibleForIntroOffer
                }
            } catch {
                self.lastProductLoadError = error.localizedDescription
                self.missingProductIDs = ProProductID.allIDs
            }
        }
        productsLoadTask = task
        await task.value
    }

    public func refreshStoreKitEntitlements() async {
        var active = Set<String>()
        let now = Date()
        for await result in Transaction.currentEntitlements {
            guard case .verified(let tx) = result else { continue }
            guard ProProductID.allIDs.contains(tx.productID) else { continue }
            if tx.revocationDate != nil { continue }
            if let exp = tx.expirationDate, exp <= now { continue }
            active.insert(tx.productID)
        }
        if storeKitActiveProductIDs != active {
            storeKitActiveProductIDs = active
        }
    }

    public func purchase(_ product: Product) async -> Bool {
        guard !isPurchasing else { return false }
        isPurchasing = true
        purchaseError = nil
        defer { isPurchasing = false }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                await handleTransactionResult(verification)
                if isStoreKitPro {
                    paywallFeature = nil
                    return true
                }
                purchaseError = "Purchase could not be verified."
                return false
            case .pending:
                purchaseError = "Purchase is pending approval."
                return false
            case .userCancelled:
                return false
            @unknown default:
                return false
            }
        } catch {
            purchaseError = error.localizedDescription
            return false
        }
    }

    public func restorePurchases() async {
        guard !isPurchasing else { return }
        isPurchasing = true
        purchaseError = nil
        defer { isPurchasing = false }
        do {
            try await AppStore.sync()
            await refreshStoreKitEntitlements()
            if isStoreKitPro {
                paywallFeature = nil
            } else {
                purchaseError = "No active Lumetto Pro purchases were found for this Apple Account."
            }
        } catch {
            purchaseError = error.localizedDescription
        }
    }

    private func handleTransactionResult(_ result: VerificationResult<Transaction>) async {
        guard case .verified(let tx) = result else { return }
        await tx.finish()
        await refreshStoreKitEntitlements()
    }
}
