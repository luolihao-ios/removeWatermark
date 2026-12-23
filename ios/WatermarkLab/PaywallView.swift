import SwiftUI
import StoreKit

struct PaywallView: View {
    @ObservedObject var model: VideoEditorModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedProductID: String = "com.luolihao.watermarklab.credits.300"

    private let accentCoral = Color(red: 0.89, green: 0.37, blue: 0.27)
    private let deepForest = Color(red: 0.08, green: 0.24, blue: 0.20)

    private var pageBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.09, green: 0.09, blue: 0.10)
            : Color(red: 0.985, green: 0.973, blue: 0.952)
    }

    private var cardSurface: Color {
        colorScheme == .dark
            ? Color(red: 0.15, green: 0.15, blue: 0.17)
            : Color.white
    }

    private var selectedCardFill: Color {
        colorScheme == .dark
            ? accentCoral.opacity(0.18)
            : accentCoral.opacity(0.09)
    }

    private var packs: [IAPProductCatalogItem] {
        let items = model.catalog.filter { $0.kind == "consumable" }
        return items.isEmpty ? VideoEditorModel.defaultCatalog : items
    }

    private var selectedPack: IAPProductCatalogItem {
        packs.first { $0.productId == selectedProductID } ?? packs.first ?? VideoEditorModel.defaultCatalog[1]
    }

    private var currentBalance: Int {
        model.wallet?.creditsBalance ?? VideoEditorModel.freeTrialCredits
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            pageBackground.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 20) {
                    heroHeader
                    freeTrialBanner
                    packCardsSection
                    savingsCallout
                    ctaButtonsSection
                    legalFooter
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 28)
            }

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.75))
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.primary.opacity(0.10), lineWidth: 1))
            }
            .padding(.top, 14)
            .padding(.trailing, 18)
            .accessibilityLabel(L10n.tr("common.close"))
        }
        .onAppear {
            if !packs.contains(where: { $0.productId == selectedProductID }), let mid = packs.dropFirst().first ?? packs.first {
                selectedProductID = mid.productId
            }
            if model.storeManager.storeProducts.isEmpty {
                Task { await model.storeManager.loadProducts() }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 620)
        #endif
    }

    // MARK: - Hero Header

    private var heroHeader: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [deepForest, Color.teal, accentCoral.opacity(0.85)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 82, height: 82)
                    .shadow(color: accentCoral.opacity(0.24), radius: 14, y: 8)

                Image(systemName: "wand.and.stars")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.top, 12)

            Text(L10n.tr("paywall.title"))
                .font(.system(size: 30, weight: .bold, design: .serif))
                .multilineTextAlignment(.center)
                .foregroundStyle(colorScheme == .dark ? .white : deepForest)

            Text(L10n.tr("paywall.subtitle"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
        }
    }

    // MARK: - Free 30s / 60-Credit Trial Banner

    private var freeTrialBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.tr("paywall.free_badge"))
                    .font(.caption2.weight(.heavy))
                    .tracking(0.6)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(deepForest, in: Capsule())

                Spacer()

                HStack(spacing: 4) {
                    Image(systemName: "bolt.fill")
                        .font(.caption2)
                    Text(L10n.fmt("paywall.free_remaining", currentBalance))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(accentCoral)
            }

            Text(L10n.tr("paywall.free_title"))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)

            Text(L10n.tr("paywall.free_desc"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.teal.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - 3 Selectable USD Credit Packs

    private var packCardsSection: some View {
        VStack(spacing: 12) {
            ForEach(packs) { pack in
                packCard(pack)
            }
        }
    }

    private func packCard(_ pack: IAPProductCatalogItem) -> some View {
        let isSelected = pack.productId == selectedProductID
        let badgeText = badgeFor(pack.productId)
        let priceText = displayPrice(for: pack)

        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                selectedProductID = pack.productId
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                HStack(spacing: 14) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? accentCoral : Color.secondary.opacity(0.45))

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(localizedPackTitle(for: pack))
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text(L10n.fmt("common.credits_unit", pack.credits))
                                .font(.caption.weight(.bold))
                                .foregroundStyle(accentCoral)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(accentCoral.opacity(0.12), in: Capsule())
                        }

                        Text(localizedPackSubtitle(for: pack))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text(priceText)
                        .font(.system(size: 20, weight: .bold, design: .serif))
                        .foregroundStyle(colorScheme == .dark ? .white : deepForest)
                        .monospacedDigit()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(isSelected ? selectedCardFill : cardSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(
                            isSelected ? accentCoral : Color.primary.opacity(0.10),
                            lineWidth: isSelected ? 2 : 1
                        )
                )

                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.4)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            pack.productId.hasSuffix(".300") ? accentCoral : deepForest,
                            in: Capsule()
                        )
                        .offset(x: -14, y: -9)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Savings Callout & CTA

    @ViewBuilder
    private var savingsCallout: some View {
        let pct = savingsPercent(for: selectedPack)
        if pct > 0 {
            HStack(spacing: 6) {
                Image(systemName: "tag.fill")
                    .font(.caption)
                    .foregroundStyle(colorScheme == .dark ? .teal : deepForest)
                Text(L10n.fmt("paywall.save_hint", pct))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(colorScheme == .dark ? .white.opacity(0.9) : deepForest)
            }
        }
    }

    private var ctaButtonsSection: some View {
        VStack(spacing: 10) {
            let storeProduct = model.storeManager.storeProducts.first { $0.id == selectedPack.productId }
            let isPurchasing = model.storeManager.purchasingProductID == selectedPack.productId

            Button {
                if let storeProduct {
                    Task { await model.purchaseProduct(storeProduct) }
                } else {
                    Task {
                        await model.storeManager.loadProducts()
                        if let reloaded = model.storeManager.storeProducts.first(where: { $0.id == selectedPack.productId }) {
                            await model.purchaseProduct(reloaded)
                        } else {
                            model.errorMessage = "App Store Connect product '\(selectedPack.productId)' is not live yet. Please configure the 3 Consumable IAP products in App Store Connect first."
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if isPurchasing {
                        ProgressView().tint(.white)
                    } else {
                        Text(L10n.fmt("paywall.cta", localizedPackTitle(for: selectedPack), displayPrice(for: selectedPack)))
                        Image(systemName: "arrow.right")
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(accentCoral, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: accentCoral.opacity(0.30), radius: 10, y: 5)
            }
            .buttonStyle(.plain)
            .disabled(model.storeManager.purchasingProductID != nil)

            if currentBalance >= 2 {
                Button {
                    dismiss()
                } label: {
                    Text(L10n.fmt("paywall.start_free", currentBalance))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(colorScheme == .dark ? .teal : deepForest)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Legal Footer

    private var legalFooter: some View {
        VStack(spacing: 10) {
            Text(L10n.tr("paywall.reassurance"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text(L10n.tr("paywall.rates"))
                .font(.caption2)
                .foregroundStyle(.secondary.opacity(0.85))
                .multilineTextAlignment(.center)

            HStack(spacing: 14) {
                Button(L10n.tr("paywall.restore")) {
                    Task { await model.restorePurchases() }
                }
                Text("·").foregroundStyle(.secondary)
                if let termsURL = URL(string: model.termsOfServiceURLString) {
                    Link(L10n.tr("paywall.terms"), destination: termsURL)
                }
                Text("·").foregroundStyle(.secondary)
                if let privacyURL = URL(string: model.privacyPolicyURLString) {
                    Link(L10n.tr("paywall.privacy"), destination: privacyURL)
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.top, 2)
        }
    }

    // MARK: - Helpers

    private func displayPrice(for pack: IAPProductCatalogItem) -> String {
        if let storeProduct = model.storeManager.storeProducts.first(where: { $0.id == pack.productId }) {
            return storeProduct.displayPrice
        }
        return String(format: "US$%.2f", pack.priceUsd)
    }

    private func localizedPackTitle(for pack: IAPProductCatalogItem) -> String {
        if pack.productId.hasSuffix(".100") { return L10n.tr("paywall.pack.starter.title") }
        if pack.productId.hasSuffix(".300") { return L10n.tr("paywall.pack.standard.title") }
        if pack.productId.hasSuffix(".800") { return L10n.tr("paywall.pack.pro.title") }
        return pack.title
    }

    private func localizedPackSubtitle(for pack: IAPProductCatalogItem) -> String {
        if pack.productId.hasSuffix(".100") { return L10n.tr("paywall.pack.starter.sub") }
        if pack.productId.hasSuffix(".300") { return L10n.tr("paywall.pack.standard.sub") }
        if pack.productId.hasSuffix(".800") { return L10n.tr("paywall.pack.pro.sub") }
        return pack.periodLabel
    }

    private func badgeFor(_ productId: String) -> String? {
        if productId.hasSuffix(".300") { return L10n.tr("paywall.badge.popular") }
        if productId.hasSuffix(".800") { return L10n.tr("paywall.badge.best") }
        return nil
    }

    private func savingsPercent(for pack: IAPProductCatalogItem) -> Int {
        guard let starter = packs.first(where: { $0.productId.hasSuffix(".100") }),
              starter.credits > 0, pack.credits > 0, pack.productId != starter.productId else {
            return 0
        }
        let baseUnit = starter.priceUsd / Double(starter.credits)
        let curUnit = pack.priceUsd / Double(pack.credits)
        guard baseUnit > 0, curUnit < baseUnit else { return 0 }
        return Int(round((1.0 - curUnit / baseUnit) * 100))
    }
}
