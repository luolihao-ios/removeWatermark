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
                        if model.wallet?.appleLinked == true {
                            Label("Apple ID 互通", systemImage: "checkmark.seal.fill")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.teal)
                        } else if model.wallet?.trialGranted == true {
                            Text("已领新机体验 10 点")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Pro 会员订阅（去试用水印 + 每期自动发点数）") {
                    ForEach(model.catalog.filter { $0.kind == "subscription" }) { item in
                        productRow(item)
                    }
                }

                Section("算力加油包（永久有效，iOS 与网页端登录同一 Apple ID 互通）") {
                    ForEach(model.catalog.filter { $0.kind == "consumable" }) { item in
                        productRow(item)
                    }
                }

                Section("计费规则与自动续费说明") {
                    Text("• 视频工具：去字幕水印 / 画质增强 / 人像抠图 2 点/秒，AI 自动字幕 1 点/秒（不足 1 秒按 1 秒计，单次最长 15 秒）；图片消除 2 点/张。\n• 清晰度倍率：1080p 收 1×；2K/4K 收 2×；超过 35fps 未抽帧收 1.5×。\n• 失败必退：云端处理异常自动 100% 全额退还冻结的点数。\n• 订阅说明：费用从 Apple ID 账户扣取，到期前 24 小时自动续订，可随时在系统「设置 → Apple ID → 订阅」中取消。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button("恢复已购订阅") {
                        Task { await model.restorePurchases() }
                    }

                    if let privacyURL = URL(string: model.privacyPolicyURLString) {
                        Link("隐私政策", destination: privacyURL)
                    }
                    if let termsURL = URL(string: model.termsOfServiceURLString) {
                        Link("用户协议（EULA）", destination: termsURL)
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
        .frame(minWidth: 500, minHeight: 500)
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
