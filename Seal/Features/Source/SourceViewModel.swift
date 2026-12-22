import Foundation
import CryptoKit
import SwiftUI

/// 自有源与统一卡密门禁的状态容器。
/// 门禁位完全来自服务端 entitlement.features，客户端只做展示与本地缓存。
@MainActor
final class SourceViewModel: ObservableObject {
    @Published private(set) var config: SourceConfig?
    @Published private(set) var entitlement: Entitlement?
    @Published private(set) var publicCatalog: SourceCatalog = .empty
    @Published private(set) var authorizedCatalog: SourceCatalog = .empty
    @Published private(set) var orders: [SourceOrder] = []
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    @Published var noticeMessage: String?

    private let client = CustomSourceClient.shared

    var deviceCode: String { CustomDeviceIdentity.code() }
    var isConfigured: Bool { client.isConfigured }
    var baseURLDescription: String { client.baseURL?.absoluteString ?? "未配置" }

    var isAuthorizedCatalogUnlocked: Bool {
        entitlement?.isActive == true && entitlement?.features.authorizedCatalog == true
    }

    var isLocationUnlocked: Bool {
        entitlement?.isActive == true && entitlement?.features.location == true
    }

    /// 展示给用户的完整目录：公开应用 + 有授权时的授权应用
    var visibleApps: [SourceAppEntry] {
        var result = publicCatalog.apps
        if isAuthorizedCatalogUnlocked {
            let existing = Set(result.map(\.id))
            result.append(contentsOf: authorizedCatalog.apps.filter { !existing.contains($0.id) })
        }
        return result
    }

    var entitlementSummary: String {
        guard let entitlement, entitlement.isActive else { return "未解锁" }
        guard let expires = entitlement.expiryDate else { return "永久授权" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return "有效期至 \(formatter.string(from: expires))"
    }

    func refresh(force: Bool = false) async {
        guard isConfigured else {
            errorMessage = SourceClientError.notConfigured.localizedDescription
            return
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        do {
            async let configTask = client.fetchConfig()
            async let entitlementTask = client.fetchEntitlement()
            async let publicTask = client.fetchPublicCatalog(force: force)
            async let ordersTask = client.fetchOrders()
            let (cfg, ent, pub, ord) = await (configTask, entitlementTask, publicTask, ordersTask)
            config = cfg
            entitlement = ent
            publicCatalog = pub
            orders = ord
            syncLocationGate()
            if let notice = cfg.notice, !notice.isEmpty {
                noticeMessage = notice
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        if isAuthorizedCatalogUnlocked {
            do {
                authorizedCatalog = try await client.fetchAuthorizedCatalog(force: force)
            } catch {
                errorMessage = error.localizedDescription
            }
        } else {
            authorizedCatalog = .empty
        }
    }

    func redeem(cardCode: String) async -> Bool {
        guard isConfigured else {
            errorMessage = SourceClientError.notConfigured.localizedDescription
            return false
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let ent = try await client.redeem(cardCode: cardCode)
            entitlement = ent
            syncLocationGate()
            noticeMessage = "卡密兑换成功，已解锁应用集与内置定位。"
            await refresh(force: true)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func recover(orderID: String) async -> Bool {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            let ent = try await client.recover(orderID: orderID)
            entitlement = ent
            syncLocationGate()
            noticeMessage = "订单恢复成功。"
            await refresh(force: true)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// 下载目录中的 IPA 并交给现有签名/安装流程
    func downloadIPA(for entry: SourceAppEntry) async throws -> URL {
        guard let url = entry.downloadURLValue else {
            throw SourceClientError.invalidURL
        }
        let token = try await client.ensureDeviceToken()
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 300
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SourceClientError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        if let expected = entry.sha256, !expected.isEmpty {
            let actual = sha256Hex(data)
            guard actual.lowercased() == expected.lowercased() else {
                throw SourceClientError.network("IPA 校验值不匹配，下载已中止。")
            }
        }
        let safeName = entry.bundleID.replacingOccurrences(of: "/", with: "_") + ".ipa"
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
        try data.write(to: target, options: .atomic)
        return target
    }

    /// 将服务端授权状态同步给内置定位内核的统一门禁
    private func syncLocationGate() {
        ActivationManager.syncFromServer(
            active: isLocationUnlocked,
            expiresAt: entitlement?.expiryDate
        )
    }

    private func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
