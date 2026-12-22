import Foundation
import Combine

/// 统一授权门禁桥接层。
/// 复刻版不再使用怪咖定位原有的离线设备码 + 激活码体系：
/// 定位能力完全由自有服务端卡密的 entitlement.features.location 控制。
/// 本类保留与原 Reloc UI / AppIntents 兼容的接口，但只读取服务端下发的授权缓存，
/// 不内置任何签名密钥，也不接受离线激活码，避免绕过服务端门禁。
final class ActivationManager: ObservableObject {
    @Published private(set) var isActivated: Bool
    @Published private(set) var expiryDate: Date?

    private static let gateKey = "dev.customsource.entitlement.location"
    private static let expiryKey = "dev.customsource.entitlement.expiry"

    init() {
        let state = Self.readGate()
        self.isActivated = state.active
        self.expiryDate = state.expiry
    }

    var deviceCode: String { CustomDeviceIdentity.code() }

    /// 供 AppIntents / 非 UI 入口即时检查当前授权状态
    static func isCurrentlyActivated() -> Bool {
        let state = readGate()
        guard state.active else { return false }
        if let expiry = state.expiry, expiry <= Date() { return false }
        return true
    }

    var statusText: String {
        guard isActivated else { return "未解锁（请在「应用集」兑换卡密）" }
        guard let expiry = expiryDate else { return "已解锁 · 永久有效" }
        let f = DateFormatter()
        f.dateStyle = .medium
        return "已解锁 · 有效期至 \(f.string(from: expiry))"
    }

    func refresh() {
        let state = Self.readGate()
        isActivated = state.active
        expiryDate = state.expiry
    }

    /// 无离线激活入口；统一由服务端卡密控制
    @discardableResult
    func activate(with input: String) -> Bool {
        isCurrentlyActivated()
    }

    func deactivate() {
        Self.syncFromServer(active: false, expiresAt: nil)
    }

    /// 由 SourceViewModel 在服务端授权状态更新后调用
    static func syncFromServer(active: Bool, expiresAt: Date?) {
        UserDefaults.standard.set(active, forKey: gateKey)
        if let expiresAt {
            UserDefaults.standard.set(expiresAt, forKey: expiryKey)
        } else {
            UserDefaults.standard.removeObject(forKey: expiryKey)
        }
        NotificationCenter.default.post(name: .customSourceEntitlementDidChange, object: nil)
    }

    private static func readGate() -> (active: Bool, expiry: Date?) {
        let active = UserDefaults.standard.bool(forKey: gateKey)
        let expiry = UserDefaults.standard.object(forKey: expiryKey) as? Date
        return (active, expiry)
    }
}

extension Notification.Name {
    static let customSourceEntitlementDidChange = Notification.Name("dev.customsource.entitlement.changed")
}
