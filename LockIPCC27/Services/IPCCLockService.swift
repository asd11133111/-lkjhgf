//
//  IPCCLockService.swift
//  LockIPCC27
//
//  一键锁 IPCC：在卡1/卡2 的 carrier bundle 配置文件里写入 IMS 注册代码，
//  然后对配置目录加 chflags 不可变标志，防止 OTA 覆盖。
//
//  原理（来自作者演示）：
//    - 在 carrier 配置文件里增加 IMS 注册键：
//        CarrierDomain = ims.mnc<MNC>.mcc460.3gppnetwork.org
//        implFormat   = imsi@carrierDomain
//        impuFormat   = imsi@carrierDomain
//    - MNC 必须与自己 SIM 卡一致（如联通 46001 → 001），否则无高清通话。
//    - 写入后把所在目录锁上（UF_IMMUTABLE），重启生效。
//
//  注意：路径与键所在层级随 iOS 版本/运营商不同而变化，执行前请确认实际路径。
//  本服务只做「写键 + 锁目录」，通过 PrivilegedAccess 获得的文件权限生效。
//

import Foundation

/// 一键锁 IPCC 的执行结果
struct IPCCLockResult {
    let plistPath: String
    let bundleDir: String
    let writtenKeys: [String]
    let locked: Bool
}

enum IPCCLockError: LocalizedError {
    case fileNotFound(String)
    case invalidPlist(String)
    case writeFailed(String)
    case lockFailed(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let p): return "找不到配置文件：\(p)"
        case .invalidPlist(let p): return "配置文件不是合法的 plist：\(p)"
        case .writeFailed(let e):   return "写入失败：\(e)"
        case .lockFailed(let e):    return "锁定目录失败：\(e)"
        }
    }
}

final class IPCCLockService {
    static let shared = IPCCLockService()
    private let fs = FileSystemService.shared

    /// 一键锁 IPCC
    /// - Parameters:
    ///   - plistPath: carrier 配置 plist 的完整路径（用户确认过的实际路径）
    ///   - mnc: SIM 卡的 MNC，3 位，如 "001"（联通 46001）
    /// - Returns: 执行结果
    func lock(plistPath: String, mnc: String) throws -> IPCCLockResult {
        // 1. 授权（一次 grant 后进程内 POSIX 调用均生效）
        _ = AccessManager.shared.provider.ensureAccess(for: plistPath)

        // 2. 读取 plist 为可变字典（用 POSIX，Foundation API 在授权目录会被沙盒拦截）
        let data = try fs.readDataPOSIX(at: plistPath)

        // 若该文件之前被锁过（带 immutable 标志），先解锁，否则 open 写入会被拒
        try? fs.setLocked(false, at: plistPath)

        var format = PropertyListSerialization.PropertyListFormat.xml
        let obj = try PropertyListSerialization.propertyList(
            from: data, options: [.mutableContainersAndLeaves], format: &format
        )
        guard var root = obj as? [String: Any] else {
            throw IPCCLockError.invalidPlist(plistPath)
        }

        // 3. 写入 IMS 注册代码（若已存在同名键则覆盖）
        let domain = "ims.mnc\(mnc).mcc460.3gppnetwork.org"
        root["CarrierDomain"] = domain
        root["implFormat"] = "imsi@carrierDomain"
        root["impuFormat"] = "imsi@carrierDomain"

        // 4. 写回，保持原格式（XML / 二进制）
        let outFormat: PropertyListSerialization.PropertyListFormat = (format == .binary) ? .binary : .xml
        let outData = try PropertyListSerialization.data(fromPropertyList: root, format: outFormat, options: 0)
        do {
            try fs.writeDataPOSIX(outData, to: plistPath)
        } catch {
            throw IPCCLockError.writeFailed(error.localizedDescription)
        }

        // 5. 锁定所在目录（防止 OTA 覆盖）
        let bundleDir = (plistPath as NSString).deletingLastPathComponent
        _ = AccessManager.shared.provider.ensureAccess(for: bundleDir)
        do {
            try fs.setLocked(true, at: bundleDir)
        } catch {
            throw IPCCLockError.lockFailed(error.localizedDescription)
        }

        return IPCCLockResult(
            plistPath: plistPath,
            bundleDir: bundleDir,
            writtenKeys: ["CarrierDomain = \(domain)", "implFormat = imsi@carrierDomain", "impuFormat = imsi@carrierDomain"],
            locked: true
        )
    }
}
