//
//  IPCCLockService.swift
//  UnlockedIPCC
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
    let locked: Bool          // 目录是否已加不可变标志
    let warning: String?      // 部分成功时的提示（如 IMS 已写入但目录锁定失败）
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

/// 锁定时保存的原始文件备份（用于一键还原）
struct IPCCBackup: Codable {
    let originalPath: String
    let originalData: Data
    let createdAt: Date
}

/// 一键还原的执行结果
struct IPCCRestoreResult {
    let plistPath: String
    let restoredFromBackup: Bool
    let unlocked: Bool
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
        // 1. 强制对目标 plist 文件本身单独授权（绕过检测时缓存的目录 token，
        //    因为写入需要该文件 inode 的可写 extension，目录 token 不保证覆盖子文件写权限）
        let grant = AccessManager.shared.provider.ensureAccess(for: plistPath, force: true)
        let grantDiag = "route=\(grant.route) token=\(grant.tokenClass) writable=\(grant.writable) detail=\(grant.detail)"

        // 提权失败（尤其 no carrier bookmark）给出可操作的明确提示
        if !grant.ok || grant.tokenClass == "none" {
            if grant.detail.contains("carrier bookmark") || grant.detail.contains("no carrier") {
                throw IPCCLockError.writeFailed(
                    "设备缺少提权所需的 iCloud Drive 引子，无法授权。请先在「设置 → 顶部Apple ID → iCloud → 启用 iCloud Drive」，然后重启本 App 再试。授权: " + grantDiag
                )
            }
            throw IPCCLockError.writeFailed("未能获得文件授权。授权: " + grantDiag)
        }
        // token 只读时直接给出明确提示，避免落到难以理解的 EPERM
        if !grant.writable && grant.tokenClass == "read" {
            throw IPCCLockError.writeFailed("系统只授予了只读权限，无法写入。授权: " + grantDiag)
        }

        // 2. 读取 plist 为可变字典（用 POSIX，Foundation API 在授权目录会被沙盒拦截）
        let data = try fs.readDataPOSIX(at: plistPath)

        // 若该文件之前被锁过（带 immutable 标志），先解锁，否则 open 写入会被拒
        try? fs.setLocked(false, at: plistPath)

        // 锁定前备份原始文件到 App 沙盒（已有备份则不覆盖，保留最初状态）
        let backupURL = self.backupURL(for: plistPath)
        if !FileManager.default.fileExists(atPath: backupURL.path) {
            let backup = IPCCBackup(originalPath: plistPath, originalData: data, createdAt: Date())
            try? JSONEncoder().encode(backup).write(to: backupURL, options: .atomic)
        }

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
            throw IPCCLockError.writeFailed(error.localizedDescription + " | 授权: " + grantDiag)
        }

        // 5. 尽力锁定，防 OTA 覆盖：
        //    ★ 关键：给【文件本身】加 immutable。不可变文件既不能改也不能删，
        //      即使父目录可写，OTA 也覆盖不掉——比锁目录更有效、且更可能成功
        //      （配置文件是 mobile 可写的，而系统目录的标志 mobile 改不了）。
        //    目录 immutable 作为额外加固，能加就加，加不上不影响文件锁。
        let bundleDir = (plistPath as NSString).deletingLastPathComponent
        _ = AccessManager.shared.provider.ensureAccess(for: bundleDir, force: true)
        _ = AccessManager.shared.provider.ensureAccess(for: plistPath, force: true)

        var details: [String] = []
        var fileLocked = false
        var dirLocked = false

        do {
            try fs.setLocked(true, at: plistPath)
            fileLocked = true
            details.append("文件锁:成功")
        } catch {
            details.append("文件锁:失败(\(error.localizedDescription))")
        }

        do {
            try fs.setLocked(true, at: bundleDir)
            dirLocked = true
            details.append("目录锁:成功")
        } catch {
            details.append("目录锁:失败(\(error.localizedDescription))")
        }

        let anyLocked = fileLocked || dirLocked
        let warning: String? = anyLocked ? nil : (
            "IMS 注册代码已写入成功，但文件和目录都无法加只读锁（\(details.joined(separator: "；"))）。" +
            "这是 iOS 权限限制：提权只授予文件读写权限，无法修改不可变标志。" +
            "重启后高清通话仍可生效；OTA 后需重新锁定。"
        )

        return IPCCLockResult(
            plistPath: plistPath,
            bundleDir: bundleDir,
            writtenKeys: ["CarrierDomain = \(domain)", "implFormat = imsi@carrierDomain", "impuFormat = imsi@carrierDomain"] + details,
            locked: anyLocked,
            warning: warning
        )
    }

    // MARK: - 一键还原

    /// 还原到锁定前的状态：解除目录锁定 + 写回原始 plist（或移除 IMS 键）
    func restore(plistPath: String) throws -> IPCCRestoreResult {
        _ = AccessManager.shared.provider.ensureAccess(for: plistPath, force: true)

        let bundleDir = (plistPath as NSString).deletingLastPathComponent
        _ = AccessManager.shared.provider.ensureAccess(for: bundleDir)

        // 1. 解除目录不可变标志（否则目录内文件无法写入）
        try? fs.setLocked(false, at: bundleDir)
        try? fs.setLocked(false, at: plistPath)

        let backupURL = self.backupURL(for: plistPath)
        let hasBackup = FileManager.default.fileExists(atPath: backupURL.path)

        // 2. 还原文件内容
        if hasBackup,
           let backupData = try? Data(contentsOf: backupURL),
           let backup = try? JSONDecoder().decode(IPCCBackup.self, from: backupData) {
            // 有备份：直接写回锁定前的原始字节，最忠实
            try fs.writeDataPOSIX(backup.originalData, to: plistPath)
        } else {
            // 无备份兜底：删除三个 IMS 键，尽量恢复
            let data = try fs.readDataPOSIX(at: plistPath)
            var format = PropertyListSerialization.PropertyListFormat.xml
            let obj = try PropertyListSerialization.propertyList(
                from: data, options: [.mutableContainersAndLeaves], format: &format
            )
            guard var root = obj as? [String: Any] else {
                throw IPCCLockError.invalidPlist(plistPath)
            }
            root.removeValue(forKey: "CarrierDomain")
            root.removeValue(forKey: "implFormat")
            root.removeValue(forKey: "impuFormat")
            let outFormat: PropertyListSerialization.PropertyListFormat = (format == .binary) ? .binary : .xml
            let outData = try PropertyListSerialization.data(fromPropertyList: root, format: outFormat, options: 0)
            try fs.writeDataPOSIX(outData, to: plistPath)
        }

        // 3. 删除备份，避免下次误用旧状态
        if hasBackup { try? FileManager.default.removeItem(at: backupURL) }

        return IPCCRestoreResult(plistPath: plistPath, restoredFromBackup: hasBackup, unlocked: true)
    }

    /// 备份文件路径：App 文档目录 / IPCCBackups / <路径hash>.backup
    private func backupURL(for plistPath: String) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("IPCCBackups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 用路径做稳定的文件名（十六进制编码，避免特殊字符）
        let hex = plistPath.utf8.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("backup-\(hex).json")
    }
}
