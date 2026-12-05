import SwiftUI
import StoreKit

struct PaywallView: View {
    @ObservedObject var model: VideoEditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("当前算力钱包")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                Image(systemName: "bolt.fill")
                                    .foregroundStyle(.teal)
                                Text("\(model.wallet?.creditsBalance ?? 10) 点")
                                    .font(.title2.bold().monospacedDigit())
                                if model.wallet?.isPro == true {
                                    Text("PRO")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.teal, in: Capsule())
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                        Spacer()
                        if model.wallet?.trialGranted == true {
                            Text("已领新机体验 10 点")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Pro 会员订阅（去除试用水印 + 每期赠送点数）") {
                    ForEach(model.catalog.filter { $0.kind == "subscription" }) { item in
                        productRow(item)
                    }
                }

                Section("算力加油包（永久有效，永不过期）") {
                    ForEach(model.catalog.filter { $0.kind == "consumable" }) { item in
                        productRow(item)
                    }
                }

                Section("计费规则与退款保障") {
                    Text("• 基础计费：2 点 / 秒（按本地切片实际秒数向上取整）。\n• 分辨率倍率：1080p 收 1×；2K/4K 超清重绘收 2×。\n• 高帧率倍率：超过 35fps 未抽帧时收 1.5×（默认自动抽帧 30fps 省点数）。\n• 风控保护：单次对话最长 15 秒；云端 API 失败自动 100% 全额退点。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button("恢复已购订阅") {
                        Task { await model.restorePurchases() }
                    }
                }
            }
            .navigationTitle("算力与会员")
            .inlineNavigationTitleIfSupported()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 480)
        #endif
    }

    @ViewBuilder
    private func productRow(_ item: IAPProductCatalogItem) -> some View {
        let storeProduct = model.storeManager.storeProducts.first { $0.id == item.productId }
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(storeProduct?.displayName ?? item.title)
                    .font(.subheadline.weight(.semibold))
                Text(item.periodLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let storeProduct {
                Button {
                    Task { await model.purchaseProduct(storeProduct) }
                } label: {
                    if model.storeManager.purchasingProductID == item.productId {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(storeProduct.displayPrice)
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.storeManager.purchasingProductID != nil)
            } else {
                Text(String(format: "$%.2f", item.priceUsd))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.teal)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.teal.opacity(0.12), in: Capsule())
            }
        }
    }
}
