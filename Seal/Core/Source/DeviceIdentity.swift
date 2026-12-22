import Foundation
import CryptoKit
import Security

/// 自有源设备身份：与怪咖定位 v1.0.7 的设备码算法保持一致
/// 形如 RLC-XXXXXX-XXXXXX-XXXXXX-XXXXXX，由 Keychain 中持久化的 UUID 派生，
/// 卸载重装后仍保持不变，供服务端做一机一码绑定。
enum CustomDeviceIdentity {
    private static let uuidKey = "dev.reloc.device.uuid"

    static func code() -> String {
        let uuid = stableUUID()
        let digest = SHA256.hash(data: Data(uuid.utf8))
        let raw = customBase32Encode(Data(digest.prefix(15))) // 15 bytes -> 24 chars
        var parts: [String] = []
        var index = raw.startIndex
        while index < raw.endIndex {
            let end = raw.index(index, offsetBy: 6, limitedBy: raw.endIndex) ?? raw.endIndex
            parts.append(String(raw[index..<end]))
            index = end
        }
        return "RLC-" + parts.joined(separator: "-")
    }

    static func normalizedCode() -> String {
        code().uppercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func stableUUID() -> String {
        if let saved = customKeychainRead(uuidKey), !saved.isEmpty {
            return saved
        }
        let fresh = UUID().uuidString
        customKeychainSave(fresh, key: uuidKey)
        return fresh
    }

    private static func customBase32Encode(_ data: Data) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0
        var value = 0
        var out = ""
        for byte in data {
            value = (value << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 {
            out.append(alphabet[(value << (5 - bits)) & 31])
        }
        return out
    }

    private static func customKeychainRead(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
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
    private static func customKeychainSave(_ value: String, key: String) -> Bool {
        let data = Data(value.utf8)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key
        ]
        var status = SecItemAdd(base.merging([kSecValueData as String: data]) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        return status == errSecSuccess
    }
}
