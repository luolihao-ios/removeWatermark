import Foundation
import StoreKit

@MainActor
final class StoreManager: ObservableObject {
    static let productIDs: [String] = [
        "com.luolihao.watermarklab.pro.weekly",
        "com.luolihao.watermarklab.pro.monthly",
        "com.luolihao.watermarklab.pro.yearly",
        "com.luolihao.watermarklab.credits.100",
        "com.luolihao.watermarklab.credits.500",
    ]

    @Published var storeProducts: [Product] = []
    @Published var isLoadingProducts = false
    @Published var purchasingProductID: String?

    private var updatesTask: Task<Void, Never>?

    deinit {
        updatesTask?.cancel()
    }

    func startListening(apiClient: CloudAPIClient, onWalletUpdated: @escaping @MainActor (UserWallet) -> Void) {
        guard updatesTask == nil else { return }
        updatesTask = Task.detached(priority: .utility) {
            for await result in Transaction.updates {
                guard case .verified(let transaction) = result else { continue }
                if let wallet = try? await apiClient.verifyIAP(signedTransactionInfo: result.jwsRepresentation) {
                    await MainActor.run { onWalletUpdated(wallet) }
                    await transaction.finish()
                }
            }
        }
    }

    func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            let loaded = try await Product.products(for: Self.productIDs)
            storeProducts = loaded.sorted { lhs, rhs in
                (Self.productIDs.firstIndex(of: lhs.id) ?? 99) < (Self.productIDs.firstIndex(of: rhs.id) ?? 99)
            }
        } catch {
            // App Store Connect 尚未配置商品时界面会自动展示后端/默认目录
        }
    }

    func purchase(
        _ product: Product,
        apiClient: CloudAPIClient
    ) async throws -> UserWallet {
        purchasingProductID = product.id
        defer { purchasingProductID = nil }
        let token = await apiClient.appAccountToken
        let result = try await product.purchase(options: [.appAccountToken(token)])
        switch result {
        case .success(let verification):
            switch verification {
            case .verified(let transaction):
                let wallet = try await apiClient.verifyIAP(signedTransactionInfo: verification.jwsRepresentation)
                await transaction.finish()
                return wallet
            case .unverified(_, let error):
                throw RepairError.message("交易签名校验失败：\(error.localizedDescription)")
            }
        case .userCancelled:
            throw CancellationError()
        case .pending:
            throw RepairError.message("购买正在等待确认，完成后点数会自动到账。")
        @unknown default:
            throw RepairError.message("未知的购买状态。")
        }
    }

    func restorePurchases(apiClient: CloudAPIClient) async throws -> UserWallet? {
        try await AppStore.sync()
        var latestWallet: UserWallet?
        for await result in Transaction.currentEntitlements {
            if case .verified(_) = result {
                latestWallet = try? await apiClient.verifyIAP(signedTransactionInfo: result.jwsRepresentation)
            }
        }
        return latestWallet
    }
}
