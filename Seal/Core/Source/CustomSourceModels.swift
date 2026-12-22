import Foundation

// MARK: - 自有源与卡密服务的数据模型
// 对应 ServerSpec/openapi.json 与 ServerCloudflare/src/index.js

struct SourceConfig: Codable, Equatable, Sendable {
    let apiVersion: String
    let catalogURL: String?
    let authorizedCatalogURL: String?
    let minClientVersion: String
    let notice: String?
    let supportURL: String?

    enum CodingKeys: String, CodingKey {
        case apiVersion = "api_version"
        case catalogURL = "catalog_url"
        case authorizedCatalogURL = "authorized_catalog_url"
        case minClientVersion = "min_client_version"
        case notice
        case supportURL = "support_url"
    }
}

struct DeviceRegisterRequest: Codable, Sendable {
    let deviceCode: String
    let platform: String
    let appVersion: String

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case platform
        case appVersion = "app_version"
    }
}

struct DeviceRegisterResponse: Codable, Equatable, Sendable {
    let deviceID: String
    let deviceToken: String
    let registeredAt: String?

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceToken = "device_token"
        case registeredAt = "registered_at"
    }
}

struct SourceFeatures: Codable, Equatable, Sendable {
    let authorizedCatalog: Bool
    let location: Bool

    enum CodingKeys: String, CodingKey {
        case authorizedCatalog = "authorized_catalog"
        case location
    }

    static let none = SourceFeatures(authorizedCatalog: false, location: false)
}

struct Entitlement: Codable, Equatable, Sendable {
    let deviceID: String
    let orderID: String?
    let status: String
    let plan: String
    let issuedAt: String?
    let expiresAt: String?
    let features: SourceFeatures
    let serverTime: String?

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case orderID = "order_id"
        case status
        case plan
        case issuedAt = "issued_at"
        case expiresAt = "expires_at"
        case features
        case serverTime = "server_time"
    }

    var isActive: Bool { status == "active" }
    var isPermanent: Bool { expiresAt == nil }

    var expiryDate: Date? {
        guard let expiresAt else { return nil }
        return ISO8601DateFormatter.shared.date(from: expiresAt)
    }
}

struct SourceOrder: Codable, Equatable, Identifiable, Sendable {
    let orderID: String
    let deviceID: String?
    let cardCode: String?
    let plan: String
    let createdAt: String
    let expiresAt: String?
    let status: String

    var id: String { orderID }

    enum CodingKeys: String, CodingKey {
        case orderID = "order_id"
        case deviceID = "device_id"
        case cardCode = "card_code"
        case plan
        case createdAt = "created_at"
        case expiresAt = "expires_at"
        case status
    }
}

struct SourceCatalog: Codable, Equatable, Sendable {
    let revision: String
    let updatedAt: String?
    let apps: [SourceAppEntry]

    enum CodingKeys: String, CodingKey {
        case revision
        case updatedAt = "updated_at"
        case apps
    }

    static let empty = SourceCatalog(revision: "0", updatedAt: nil, apps: [])
}

struct SourceAppEntry: Codable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let bundleID: String
    let version: String
    let build: String?
    let minIOS: String?
    let sizeBytes: Int64?
    let sha256: String?
    let downloadURL: String
    let iconURL: String?
    let category: String?
    let requiresEntitlement: Bool?
    let notes: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case bundleID = "bundle_id"
        case version
        case build
        case minIOS = "min_ios"
        case sizeBytes = "size_bytes"
        case sha256
        case downloadURL = "download_url"
        case iconURL = "icon_url"
        case category
        case requiresEntitlement = "requires_entitlement"
        case notes
    }

    var downloadURLValue: URL? { URL(string: downloadURL) }
    var isEntitlementGated: Bool { requiresEntitlement == true }
}

struct SourceAPIErrorBody: Codable, Sendable {
    let error: SourceAPIErrorDetail?
}

struct SourceAPIErrorDetail: Codable, Sendable {
    let code: String
    let message: String
}

enum SourceClientError: LocalizedError, Equatable, Sendable {
    case notConfigured
    case invalidURL
    case unauthorized
    case entitlementRequired
    case notActivated
    case cardAlreadyUsed
    case cardExpired
    case cardRevoked
    case invalidCard
    case deviceMismatch
    case orderNotFound
    case server(code: String, message: String)
    case httpStatus(Int)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "尚未配置自有源服务器地址，请在构建配置中填写 CustomSourceBaseURL。"
        case .invalidURL:
            return "服务器地址无效。"
        case .unauthorized:
            return "设备未注册或凭据已失效，请重新初始化。"
        case .entitlementRequired:
            return "该内容需要有效的卡密授权。"
        case .notActivated:
            return "本设备尚未兑换卡密。"
        case .cardAlreadyUsed:
            return "该卡密已绑定其他设备或已使用。"
        case .cardExpired:
            return "卡密已过期。"
        case .cardRevoked:
            return "卡密已被吊销。"
        case .invalidCard:
            return "卡密无效，请检查输入。"
        case .deviceMismatch:
            return "该卡密绑定了其他设备。"
        case .orderNotFound:
            return "订单不属于本设备，无法恢复。"
        case .server(let code, let message):
            return "\(message)（\(code)）"
        case .httpStatus(let code):
            return "服务器返回异常状态 \(code)。"
        case .network(let message):
            return "网络请求失败：\(message)"
        }
    }
}

private extension ISO8601DateFormatter {
    static let shared: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
