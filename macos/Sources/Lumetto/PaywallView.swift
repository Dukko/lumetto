// Calm Paper/Brass Paywall Sheet & subtle PRO pill badges (Plan 002).
// Shared between macOS and iOS.
import StoreKit
import SwiftUI

/// Subtle pill badge placed next to locked Lumetto Pro entry points.
struct ProBadge: View {
    let feature: ProFeature
    @ObservedObject private var entitlements = EntitlementStore.shared

    var body: some View {
        if !entitlements.has(feature) {
            Text("PRO")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(0.6)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .foregroundStyle(Color.canvas)
                .background(Color.brass, in: Capsule())
                .accessibilityLabel("Lumetto Pro feature")
        }
    }
}

/// Calm, Paper/Brass-themed StoreKit 2 paywall sheet with zero dark patterns.
struct PaywallSheet: View {
    let highlightedFeature: ProFeature?
    @ObservedObject private var entitlements = EntitlementStore.shared
    @Environment(\.dismiss) private var dismiss

    @StateObject private var selectedID = Box(ProProductID.yearly.rawValue)

    private struct FallbackPlan: Identifiable {
        let id: String
        let title: String
        let price: String
        let detail: String
        let badge: String?
        let hasTrial: Bool
    }

    private var fallbackPlans: [FallbackPlan] {
        [
            FallbackPlan(
                id: ProProductID.yearly.rawValue,
                title: "Yearly",
                price: "$29.99 / year",
                detail: entitlements.isEligibleForIntroOffer ? "14-day free trial · Save 50%" : "Save 50% · Cancel anytime",
                badge: "Best Value",
                hasTrial: entitlements.isEligibleForIntroOffer
            ),
            FallbackPlan(
                id: ProProductID.monthly.rawValue,
                title: "Monthly",
                price: "$4.99 / month",
                detail: entitlements.isEligibleForIntroOffer ? "14-day free trial · Cancel anytime" : "Billed monthly · Cancel anytime",
                badge: nil,
                hasTrial: entitlements.isEligibleForIntroOffer
            ),
            FallbackPlan(
                id: ProProductID.lifetime.rawValue,
                title: "Lifetime",
                price: "$44.99 once",
                detail: "One-time purchase · Universal macOS & iOS",
                badge: nil,
                hasTrial: false
            ),
        ]
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            ScrollView { content.padding(24) }
            Divider()
            footer.padding(.horizontal, 24).padding(.vertical, 14)
        }
        .background(Color.canvas)
        .frame(width: 520, height: 640)
        .task { await entitlements.loadProducts(force: entitlements.products.count < ProProductID.allIDs.count) }
        #else
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    content
                    footer
                }
                .padding(20)
            }
            .background(Color.canvas)
            .navigationTitle("Lumetto Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        entitlements.paywallFeature = nil
                        dismiss()
                    }
                }
            }
        }
        .task { await entitlements.loadProducts(force: entitlements.products.count < ProProductID.allIDs.count) }
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "sun.horizon.fill")
                        .font(.title2)
                        .foregroundStyle(Color.brass)
                    Text("Lumetto Pro")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Color.parchment)
                }
                Text("Automation for scheduling, Busy Mirroring, Markdown vaults, and BYOK AI. Calendar, Reminders, Trello, Quick Capture, and Self-Hosted mode stay free.")
                    .font(.callout)
                    .foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 4 Pro Pillars
            VStack(spacing: 10) {
                ForEach(ProFeature.allCases) { feature in
                    let focused = feature == highlightedFeature
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: feature.icon)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.brass)
                            .frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(feature.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.parchment)
                            Text(feature.subtitle)
                                .font(.caption)
                                .foregroundStyle(Color.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(
                        focused ? Color.brass.opacity(0.12) : Color.surface,
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(focused ? Color.brass : Color.hairline, lineWidth: 1)
                    )
                }
            }

            // Plan selector
            VStack(spacing: 8) {
                ForEach(fallbackPlans) { plan in
                    let product = entitlements.products.first { $0.id == plan.id }
                    let priceText = product.map { p in
                        plan.id == ProProductID.yearly.rawValue ? "\(p.displayPrice) / year"
                            : plan.id == ProProductID.monthly.rawValue ? "\(p.displayPrice) / month"
                            : "\(p.displayPrice) once"
                    } ?? plan.price
                    let selected = selectedID.value == plan.id
                    Button { selectedID.value = plan.id } label: {
                        HStack {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected ? Color.brass : Color.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(plan.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.parchment)
                                    if let badge = plan.badge {
                                        Text(badge)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .foregroundStyle(Color.canvas)
                                            .background(Color.brass, in: Capsule())
                                    }
                                }
                                Text(plan.detail).font(.caption).foregroundStyle(Color.muted)
                            }
                            Spacer()
                            Text(priceText)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.parchment)
                                .monospacedDigit()
                        }
                        .padding(12)
                        .background(selected ? Color.brass.opacity(0.14) : Color.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(selected ? Color.brass : Color.hairline, lineWidth: selected ? 1.5 : 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if let error = entitlements.purchaseError {
                VStack(alignment: .leading, spacing: 6) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(Color.danger)
                    Button("Try Again") {
                        entitlements.purchaseError = nil
                        Task { await entitlements.loadProducts(force: true) }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.brass)
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var primaryButtonTitle: String {
        if entitlements.isPurchasing { return "Processing…" }
        if entitlements.isLoadingProducts && entitlements.product(for: selectedID.value) == nil { return "Loading plans…" }
        if selectedID.value == ProProductID.lifetime.rawValue { return "Unlock Lifetime" }
        return entitlements.isEligibleForIntroOffer ? "Start 14-day free trial" : "Subscribe"
    }

    private var renewalDisclosure: String {
        if selectedID.value == ProProductID.lifetime.rawValue {
            return "One-time purchase billed to your Apple Account. Covers iPhone, iPad, and Mac with no recurring renewal."
        }
        let timing = entitlements.isEligibleForIntroOffer
            ? "after the 14-day free trial ends"
            : "at confirmation of purchase"
        return "Payment is charged to your Apple Account \(timing). Subscriptions renew automatically unless canceled at least 24 hours before the end of the current period. Manage or cancel anytime in Apple Account Settings."
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Button {
                purchaseSelected()
            } label: {
                Text(primaryButtonTitle)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.brass)
            .disabled(entitlements.isPurchasing || (entitlements.isLoadingProducts && entitlements.product(for: selectedID.value) == nil))

            Text(renewalDisclosure)
                .font(.caption2)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 16) {
                Button("Restore Purchases") {
                    Task { await entitlements.restorePurchases() }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(Color.muted)

                Link("Privacy Policy", destination: EntitlementStore.privacyPolicyURL)
                    .font(.caption)
                    .foregroundStyle(Color.muted)

                Link("Terms of Use", destination: EntitlementStore.termsOfUseURL)
                    .font(.caption)
                    .foregroundStyle(Color.muted)

                #if os(macOS)
                Spacer()
                Button("Not Now") {
                    entitlements.paywallFeature = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                #endif
            }
        }
    }

    private func purchaseSelected() {
        Task {
            if entitlements.product(for: selectedID.value) == nil {
                await entitlements.loadProducts(force: true)
            }
            guard let product = entitlements.product(for: selectedID.value) else {
                entitlements.purchaseError = entitlements.unavailableProductMessage(for: selectedID.value)
                return
            }
            if await entitlements.purchase(product) {
                dismiss()
            }
        }
    }
}
