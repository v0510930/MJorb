import Foundation
import Security

/// 自有源 / 卡密服务客户端，对接 Cloudflare Workers 免费层。
/// 所有授权判定以服务端返回的 entitlement.features 为准，客户端不做本地绕过。
actor CustomSourceClient {
    static let shared = CustomSourceClient()

    private let tokenKey = "dev.customsource.device.token"
    private let catalogCacheKey = "dev.customsource.catalog.public"
    private let authorizedCatalogCacheKey = "dev.customsource.catalog.authorized"
    private let etagKey = "dev.customsource.catalog.etag"
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    private var cachedDeviceToken: String?
    private var cachedPublicCatalog: SourceCatalog?
    private var cachedAuthorizedCatalog: SourceCatalog?

    // MARK: - 基础地址

    var baseURL: URL? {
        if let info = Bundle.main.infoDictionary?["CustomSourceBaseURL"] as? String,
           !info.isEmpty, info != "REPLACE_WITH_WORKERS_URL",
           let url = URL(string: info) {
            return url
        }
        return URL(string: AppConfiguration.CustomSource.defaultBaseURL)
    }

    var isConfigured: Bool { baseURL != nil }

    // MARK: - 设备注册

    func ensureDeviceToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let cached = cachedDeviceToken ?? sourceKeychainRead(tokenKey), !cached.isEmpty {
            return cached
        }
        guard let base = baseURL else { throw SourceClientError.notConfigured }
        let request = DeviceRegisterRequest(
            deviceCode: CustomDeviceIdentity.code(),
            platform: "ios",
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        )
        let data = try encoder.encode(request)
        let response: DeviceRegisterResponse = try await send(
            method: "POST",
            url: base.appendingPathComponent("api/v1/device/register"),
            body: data,
            bearer: nil,
            cacheName: nil,
            etag: nil
        )
        sourceKeychainSave(response.deviceToken, key: tokenKey)
        cachedDeviceToken = response.deviceToken
        return response.deviceToken
    }

    // MARK: - 配置与目录

    func fetchConfig() async throws -> SourceConfig {
        guard let base = baseURL else { throw SourceClientError.notConfigured }
        return try await send(
            method: "GET",
            url: base.appendingPathComponent("api/v1/config"),
            body: nil,
            bearer: nil,
            cacheName: nil,
            etag: nil
        )
    }

    func fetchPublicCatalog(force: Bool = false) async throws -> SourceCatalog {
        guard let base = baseURL else { throw SourceClientError.notConfigured }
        let token = try await ensureDeviceToken()
        let url = base.appendingPathComponent("api/v1/catalog")
        let etag = force ? nil : UserDefaults.standard.string(forKey: etagKey + ".public")
        do {
            let catalog: SourceCatalog = try await send(
                method: "GET",
                url: url,
                body: nil,
                bearer: token,
                cacheName: "public",
                etag: etag
            )
            cachedPublicCatalog = catalog
            UserDefaults.standard.set(try encoder.encode(catalog), forKey: catalogCacheKey)
            return catalog
        } catch SourceClientError.httpStatus(304) {
            if let cached = cachedPublicCatalog ?? cachedCatalog(forKey: catalogCacheKey) {
                return cached
            }
            return try await send(method: "GET", url: url, body: nil, bearer: token, cacheName: "public", etag: nil)
        }
    }

    func fetchAuthorizedCatalog(force: Bool = false) async throws -> SourceCatalog {
        guard let base = baseURL else { throw SourceClientError.notConfigured }
        let token = try await ensureDeviceToken()
        let url = base.appendingPathComponent("api/v1/catalog/authorized")
        let etag = force ? nil : UserDefaults.standard.string(forKey: etagKey + ".authorized")
        do {
            let catalog: SourceCatalog = try await send(
                method: "GET",
                url: url,
                body: nil,
                bearer: token,
                cacheName: "authorized",
                etag: etag
            )
            cachedAuthorizedCatalog = catalog
            UserDefaults.standard.set(try encoder.encode(catalog), forKey: authorizedCatalogCacheKey)
            return catalog
        } catch SourceClientError.httpStatus(304) {
            if let cached = cachedAuthorizedCatalog ?? cachedCatalog(forKey: authorizedCatalogCacheKey) {
                return cached
            }
            return try await send(method: "GET", url: url, body: nil, bearer: token, cacheName: "authorized", etag: nil)
        }
    }

    private func cachedCatalog(forKey key: String) -> SourceCatalog? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? decoder.decode(SourceCatalog.self, from: data)
    }

    // MARK: - 卡密与授权

    func redeem(cardCode: String) async throws -> Entitlement {
        guard let base = baseURL else { throw SourceClientError.notConfigured }
        let token = try await ensureDeviceToken()
        struct Body: Encodable { let card_code: String }
        let data = try encoder.encode(Body(card_code: cardCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()))
        return try await send(
            method: "POST",
            url: base.appendingPathComponent("api/v1/card/redeem"),
            body: data,
            bearer: token,
            cacheName: nil,
            etag: nil
        )
    }

    func fetchEntitlement() async throws -> Entitlement? {
        guard let base = baseURL else { throw SourceClientError.notConfigured }
        let token = try await ensureDeviceToken()
        do {
            return try await send(
                method: "GET",
                url: base.appendingPathComponent("api/v1/entitlement"),
                body: nil,
                bearer: token,
                cacheName: nil,
                etag: nil
            )
        } catch SourceClientError.notActivated {
            return nil
        }
    }

    func recover(orderID: String) async throws -> Entitlement {
        guard let base = baseURL else { throw SourceClientError.notConfigured }
        let token = try await ensureDeviceToken()
        struct Body: Encodable { let order_id: String }
        let data = try encoder.encode(Body(order_id: orderID.trimmingCharacters(in: .whitespacesAndNewlines)))
        return try await send(
            method: "POST",
            url: base.appendingPathComponent("api/v1/order/recover"),
            body: data,
            bearer: token,
            cacheName: nil,
            etag: nil
        )
    }

    func fetchOrders() async throws -> [SourceOrder] {
        guard let base = baseURL else { throw SourceClientError.notConfigured }
        let token = try await ensureDeviceToken()
        struct Response: Decodable { let orders: [SourceOrder] }
        let result: Response = try await send(
            method: "GET",
            url: base.appendingPathComponent("api/v1/orders"),
            body: nil,
            bearer: token,
            cacheKey: nil
        )
        return result.orders
    }

    // MARK: - 通用请求

    private func send<T: Decodable & Sendable>(
        method: String,
        url: URL,
        body: Data?,
        bearer: String?,
        cacheName: String?,
        etag: String?
    ) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("SealCustom/1.0", forHTTPHeaderField: "User-Agent")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw SourceClientError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw SourceClientError.network("无 HTTP 响应")
        }
        if http.statusCode == 304 {
            throw SourceClientError.httpStatus(304)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw mapError(status: http.statusCode, data: data)
        }
        if let newETag = http.value(forHTTPHeaderField: "ETag"), let cacheName {
            UserDefaults.standard.set(newETag, forKey: etagKey + "." + cacheName)
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw SourceClientError.network("响应解析失败：\(error.localizedDescription)")
        }
    }

    private func mapError(status: Int, data: Data) -> SourceClientError {
        let code = (try? decoder.decode(SourceAPIErrorBody.self, from: data))?.error?.code
        switch (status, code) {
        case (401, _): return .unauthorized
        case (403, "ENTITLEMENT_REQUIRED"): return .entitlementRequired
        case (403, "DEVICE_MISMATCH"): return .deviceMismatch
        case (404, "NOT_ACTIVATED"): return .notActivated
        case (409, _): return .cardAlreadyUsed
        case (410, "CARD_EXPIRED"): return .cardExpired
        case (410, "CARD_REVOKED"): return .cardRevoked
        case (410, _): return .cardExpired
        case (422, "INVALID_CARD"): return .invalidCard
        case (403, "ORDER_NOT_FOUND"), (404, "ORDER_NOT_FOUND"): return .orderNotFound
        default:
            if let detail = try? decoder.decode(SourceAPIErrorBody.self, from: data)?.error {
                return .server(code: detail.code, message: detail.message)
            }
            return .httpStatus(status)
        }
    }

    // MARK: - Keychain（设备令牌）

    private func sourceKeychainRead(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.customsource.service",
            kSecAttrAccount as String: key,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    private func sourceKeychainSave(_ value: String, key: String) -> Bool {
        let data = Data(value.utf8)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.customsource.service",
            kSecAttrAccount as String: key
        ]
        var status = SecItemAdd(base.merging([kSecValueData as String: data]) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        return status == errSecSuccess
    }
}
