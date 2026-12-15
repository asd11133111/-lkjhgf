//
//  ActivationKit.swift
//  LockIPCC27
//
//  离线一机一码校验核心。
//  算法：activationCode = HMAC-SHA256(secret, machineCode) 的前 16 位十六进制，
//        按 4-4-4-4 分组，例如 BCB5-012D-AA8D-514A。
//  同一 secret + 同一 machineCode 在网页出码工具 / Python 工具 / 本 App 算出的码完全一致。
//

import Foundation
import CryptoKit
import UIKit

enum ActivationKit {

    // MARK: - 密钥（必须与出码工具里的密钥一致）
    // 修改这里后，出码工具里的 SECRET 也要同步修改，否则两边算出的码对不上。
    static let secret = "LockIPCC27-2026-activation-key"

    // MARK: - 机型代号 → 商品名（常见型号，未列出的显示代号本身）
    private static let modelMap: [String: String] = [
        "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16",
        "iPhone17,4": "iPhone 16 Plus",
        "iPhone17,5": "iPhone 16e",
        "iPhone16,1": "iPhone 15 Pro",
        "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone14,7": "iPhone 14",
        "iPhone14,8": "iPhone 14 Plus",
        "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone13,1": "iPhone 12 mini",
        "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro",
        "iPhone13,4": "iPhone 12 Pro Max"
    ]

    // MARK: - 设备信息

    /// 机型代号，如 iPhone17,2
    static func machineIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }

    /// 商品机型名，如 iPhone 16 Pro Max
    static func modelName() -> String {
        let id = machineIdentifier()
        return modelMap[id] ?? id
    }

    /// 系统版本，如 18.3 (22D72)
    static func osVersion() -> String {
        let v = UIDevice.current.systemVersion
        let build = osBuildNumber()
        return build.isEmpty ? "iOS \(v)" : "iOS \(v) (\(build))"
    }

    private static func osBuildNumber() -> String {
        var size = 0
        sysctlbyname("kern.osproductversion", nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("kern.osproductversion", &buf, &size, nil, 0)
        // kern.osproductversion 给的是版本号；构建号用 kern.osversion
        var size2 = 0
        sysctlbyname("kern.osversion", nil, &size2, nil, 0)
        guard size2 > 0 else { return "" }
        var buf2 = [CChar](repeating: 0, count: size2)
        sysctlbyname("kern.osversion", &buf2, &size2, nil, 0)
        return String(cString: buf2)
    }

    /// 序列号：iOS 无公开 API 读取。返回 device ID 派生值作展示占位，
    /// 真实序列号需 MDM / 私有 API，且涉及隐私，本工程不采集。
    static func serialDisplay() -> String {
        let seed = stableDeviceID() + "-serial"
        let h = SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02X", $0) }.joined()
        return String(h.prefix(12))
    }

    // MARK: - 机器码

    /// 稳定设备 ID：存 Keychain，卸载重装 / 重签名(Bundle ID 变化)后仍不变。
    /// 不用 IDFV 是因为它随签名证书/Bundle ID 变化，客户更新 App 会导致机器码改变。
    private static let keychainKey = "com.lockipcc27.deviceUUID"

    private static func stableDeviceID() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: keychainKey,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        let uuid = UUID().uuidString
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: keychainKey,
            kSecValueData as String: Data(uuid.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        SecItemAdd(add as CFDictionary, nil)
        return uuid
    }

    /// 机器码：稳定设备 ID 的 SHA256 前 12 位十六进制，格式 MC-XXXX-XXXX-XXXX。
    static func machineCode() -> String {
        let hex = SHA256.hash(data: Data(stableDeviceID().utf8)).map { String(format: "%02X", $0) }.joined()
        let s = String(hex.prefix(12))
        var groups: [String] = []
        var i = s.startIndex
        while i < s.endIndex {
            let end = s.index(i, offsetBy: 4, limitedBy: s.endIndex) ?? s.endIndex
            groups.append(String(s[i..<end]))
            i = end
        }
        return "MC-" + groups.joined(separator: "-")
    }

    // MARK: - 激活码

    /// 由机器码算出应有的激活码（与出码工具算法一致）。
    static func expectedCode(for machine: String) -> String {
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(machine.utf8), using: key)
        let hex = mac.map { String(format: "%02X", $0) }.joined()
        let s = String(hex.prefix(16))
        var groups: [String] = []
        var i = s.startIndex
        while i < s.endIndex {
            let end = s.index(i, offsetBy: 4, limitedBy: s.endIndex) ?? s.endIndex
            groups.append(String(s[i..<end]))
            i = end
        }
        return groups.joined(separator: "-")
    }

    /// 校验用户输入的激活码是否与本机机器码匹配。
    static func verify(_ input: String) -> Bool {
        let normalize: (String) -> String = { raw in
            raw.trimmingCharacters(in: .whitespacesAndNewlines)
               .replacingOccurrences(of: " ", with: "")
               .uppercased()
        }
        return normalize(input) == normalize(expectedCode(for: machineCode()))
    }
}
