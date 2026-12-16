//
//  IPCCLockService.swift
//  UnlockedIPCC
//
//  一键锁 IPCC：在卡1/卡2 的 carrier bundle 配置文件里写入 IMS 注册代码，
//  然后对配置目录加 chflags 不可变标志，防止 OTA 覆盖。
//
//  原理（来自作者演示视频 + 运营商配置实测）：
//    - 在 carrier 配置文件的【IMSConfig → SIM】层级增加 IMS 注册键：
//        CarrierDomain = ims.mnc<MNC>.mcc460.3gppnetwork.org
//        impiFormat   = imsi@carrierDomain
//        impuFormat   = imsi@carrierDomain
//    - 注意：必须写在 IMSConfig.SIM 子字典里，不能写在 plist 根层级；
//      键名是 impiFormat（IMPI），不是 implFormat。写错层级/键名会导致
//      IMS 注册失败，高清语音出不来，甚至无法通话。
//    - MNC 必须与自己 SIM 卡一致（如电信 46011 → 011），否则无高清通话。
//    - 写入后把所在目录锁上（UF_IMMUTABLE），重启生效。
//
//  注意：路径与键所在层级随 iOS 版本/运营商不同而变化，执行前请确认实际路径。
//  本服务只做「写键 + 锁目录」，通过 PrivilegedAccess 获得的文件权限生效。
//

import Foundation

/// 单个 Carrier Bundles 目录的锁定 / 解锁结果
struct CarrierDirLockStatus: Identifiable {
    let name: String
    let path: String
    let ok: Bool
    let detail: String
    var id: String { path }
}

/// 一键锁 IPCC 的执行结果
struct IPCCLockResult {
    let plistPath: String
    let bundleDir: String
    let writtenKeys: [String]
    let fileLocked: Bool      // 配置文件本身是否已加不可变标志
    let locked: Bool          // 配置文件或目录是否已加不可变标志
    let warning: String?      // 部分成功时的提示（如 IMS 已写入但目录锁定失败）
    let directoryStatuses: [CarrierDirLockStatus]
}

/// 「一键锁定全部卡槽」中单个配置文件的处理结果
struct IPCCBatchFileStatus: Identifiable {
    let name: String
    let path: String
    let mnc: String
    let ok: Bool
    let skipped: Bool
    let detail: String
    var id: String { path }
}

/// 「一键锁定全部卡槽」执行结果
struct IPCCLockAllResult {
    let files: [IPCCBatchFileStatus]
    let successCount: Int
    let totalCount: Int
    let directoryStatuses: [CarrierDirLockStatus]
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
    let directoryStatuses: [CarrierDirLockStatus]
}

final class IPCCLockService {
    static let shared = IPCCLockService()
    private let fs = FileSystemService.shared

    /// 截图里 Carrier Bundles 下的四个目录，全部纳入一键锁定 / 一键还原
    private let carrierDirs: [(name: String, path: String)] = [
        ("BundleLinks", "/private/var/mobile/Library/Carrier Bundles/BundleLinks"),
        ("ICCIDCache",  "/private/var/mobile/Library/Carrier Bundles/ICCIDCache"),
        ("Library",     "/private/var/mobile/Library/Carrier Bundles/Library"),
        ("Overlay",     "/private/var/mobile/Library/Carrier Bundles/Overlay")
    ]

    /// 供界面读取真实锁定状态：四个 Carrier Bundles 目录路径
    var carrierDirectoryPaths: [String] {
        carrierDirs.map { $0.path }
    }

    /// 读取某个路径当前是否带 UF_IMMUTABLE（用户级不可变）标志
    func isUserImmutable(at path: String) -> Bool {
        guard let flags = try? fs.flags(at: path) else { return false }
        return (flags & UInt32(FileFlags.userImmutable)) != 0
    }

    /// 从文件系统回读当前锁定状态，用于 App 启动 / 操作后刷新界面顶部状态灯
    func currentLockStatus(plistPath: String?) -> (fileLocked: Bool, dirLockedCount: Int, dirTotal: Int) {
        let fileLocked = plistPath.map { isUserImmutable(at: $0) } ?? false
        let dirLockedCount = carrierDirectoryPaths.filter { isUserImmutable(at: $0) }.count
        return (fileLocked, dirLockedCount, carrierDirectoryPaths.count)
    }

    /// 把 IMS 注册键写到正确的层级：IMSConfig → SIM（不是 plist 根层级）。
    /// 这是视频/权威教程里的真实位置；之前写在根层级会导致 IMS 注册失败、
    /// 高清语音出不来，甚至打不了电话。
    /// - 键名用标准的 impiFormat（不是 implFormat），与运营商配置一致。
    /// - 只在 IMSConfig.SIM 里增改这三个键，保留原 plist 的其他所有内容。
    /// - Returns: 写入的域名 + 供结果展示的键值描述
    private func writeIMSKeys(in root: inout [String: Any], mnc: String) -> (domain: String, lines: [String]) {
        let domain = "ims.mnc\(mnc).mcc460.3gppnetwork.org"

        // 取（或新建）IMSConfig → SIM 子字典，保留已有内容
        var imsConfig = root["IMSConfig"] as? [String: Any] ?? [:]
        var sim = imsConfig["SIM"] as? [String: Any] ?? [:]

        sim["CarrierDomain"] = domain
        sim["impiFormat"] = "imsi@carrierDomain"
        sim["impuFormat"] = "imsi@carrierDomain"

        imsConfig["SIM"] = sim
        root["IMSConfig"] = imsConfig

        let lines = [
            "IMSConfig → SIM → CarrierDomain = \(domain)",
            "IMSConfig → SIM → impiFormat = imsi@carrierDomain",
            "IMSConfig → SIM → impuFormat = imsi@carrierDomain"
        ]
        return (domain, lines)
    }

    /// 一键锁 IPCC
    /// - Parameters:
    ///   - plistPath: carrier 配置 plist 的完整路径（用户确认过的实际路径）
    ///   - mnc: SIM 卡的 MNC，3 位，如 "001"（联通 46001）
    /// - Returns: 执行结果
    func lock(plistPath: String, mnc: String) throws -> IPCCLockResult {
        // 已锁定的文件：IMS 代码此前已写入，immutable 文件只能拿到只读授权，
        // 重复写入会误报"系统只授予了只读权限"。直接按已锁定成功返回，跳过写入。
        if isUserImmutable(at: plistPath) {
            let bundleDir = (plistPath as NSString).deletingLastPathComponent
            return IPCCLockResult(
                plistPath: plistPath,
                bundleDir: bundleDir,
                writtenKeys: ["IMS 代码此前已写入，本次跳过重复写入"],
                fileLocked: true,
                locked: true,
                warning: nil,
                directoryStatuses: lockCarrierDirectories()
            )
        }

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

        // 如果之前已经锁过四个目录，先统一解锁，避免目录不可变影响本次写文件
        _ = unlockCarrierDirectories()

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

        // 3. 写入 IMS 注册代码到正确层级 IMSConfig → SIM（保留其他内容）
        let written = writeIMSKeys(in: &root, mnc: mnc)
        let domain = written.domain

        // 4. 写回，保持原格式（XML / 二进制）
        let outFormat: PropertyListSerialization.PropertyListFormat = (format == .binary) ? .binary : .xml
        let outData = try PropertyListSerialization.data(fromPropertyList: root, format: outFormat, options: 0)
        do {
            try fs.writeDataPOSIX(outData, to: plistPath)
        } catch {
            throw IPCCLockError.writeFailed(error.localizedDescription + " | 授权: " + grantDiag)
        }

        // 5. 尽力锁定，防 OTA 覆盖：
        //    ★ 给【文件本身】加 immutable；同时把 Carrier Bundles 下的四个目录
        //      （BundleLinks / ICCIDCache / Library / Overlay）全部加 immutable。
        //    逐个单独授权并单独报告，避免一个目录失败拖垮整体结果。
        let bundleDir = (plistPath as NSString).deletingLastPathComponent
        _ = AccessManager.shared.provider.ensureAccess(for: plistPath, force: true)

        var details: [String] = []
        var fileLocked = false

        do {
            try fs.setLocked(true, at: plistPath)
            fileLocked = true
            details.append("配置文件锁:成功")
        } catch {
            details.append("配置文件锁:失败(\(error.localizedDescription))")
        }

        let dirStatuses = lockCarrierDirectories()
        let dirOK = dirStatuses.filter { $0.ok }.count
        details.append("四个目录锁:\(dirOK)/\(dirStatuses.count) 成功")
        for s in dirStatuses {
            details.append("  \(s.name)：\(s.ok ? "成功" : "失败(\(s.detail))")")
        }

        let anyLocked = fileLocked || dirOK > 0
        var warning: String?
        if !anyLocked {
            warning = "IMS 注册代码已写入成功，但配置文件和四个目录都无法加只读锁（\(details.joined(separator: "；"))）。" +
                "这是 iOS 权限限制：提权只授予文件读写权限，无法修改不可变标志。" +
                "重启后高清通话仍可生效；OTA 后需重新锁定。"
        } else if dirOK < dirStatuses.count {
            warning = "配置文件已锁定，但四个目录中有 \(dirStatuses.count - dirOK) 个未能加只读锁，详见结果列表。"
        }

        return IPCCLockResult(
            plistPath: plistPath,
            bundleDir: bundleDir,
            writtenKeys: written.lines,
            fileLocked: fileLocked,
            locked: anyLocked,
            warning: warning,
            directoryStatuses: dirStatuses
        )
    }

    // MARK: - 一键锁定全部卡槽

    /// 对检测到的每个 carrier 配置分别写入 IMS 注册代码并锁定配置文件；
    /// 每个文件用它【自身文件名解析出的 MNC】，绝不用界面上填写的那一个 MNC，
    /// 这样卡1、卡2各写各的运营商代码，互不串台。
    /// 四个共享目录只需在全部文件处理完后统一锁一次。
    ///
    /// - Parameter profiles: 自动检测得到的候选配置（含各自 mnc、是否在用卡位）
    func lockAll(profiles: [CarrierProfile]) -> IPCCLockAllResult {
        // 先统一解锁四个目录，避免上一次锁过导致写不进 plist
        _ = unlockCarrierDirectories()

        var fileStatuses: [IPCCBatchFileStatus] = []
        var anyFileLocked = false

        for profile in profiles {
            // Default 兜底文件没有 MNC，无法构造合法的 CarrierDomain，跳过
            guard !profile.mnc.isEmpty else {
                fileStatuses.append(IPCCBatchFileStatus(
                    name: profile.displayName, path: profile.path, mnc: "",
                    ok: false, skipped: true, detail: "Default 兜底文件无 MNC，已跳过"
                ))
                continue
            }

            // 已锁定的文件：IMS 代码此前已写入，且 immutable 文件只能拿到只读授权，
            // 重复写入必然报"系统只授予了只读权限"。直接按成功跳过，避免满屏红叉。
            if isUserImmutable(at: profile.path) {
                let slotTag = profile.inUseSlot.map { " · 卡\($0)在用" } ?? ""
                fileStatuses.append(IPCCBatchFileStatus(
                    name: profile.displayName + slotTag,
                    path: profile.path,
                    mnc: profile.mnc,
                    ok: true, skipped: false,
                    detail: "已锁定 · IMS 代码此前已写入，跳过重复写入"
                ))
                continue
            }

            // 只对该文件做：授权 → 读 → 备份 → 写 IMS（用该文件自己的 MNC）→ 锁文件
            do {
                let single = try lockOneFile(plistPath: profile.path, mnc: profile.mnc)
                anyFileLocked = anyFileLocked || single.fileLocked
                let slotTag = profile.inUseSlot.map { " · 卡\($0)在用" } ?? ""
                fileStatuses.append(IPCCBatchFileStatus(
                    name: profile.displayName + slotTag,
                    path: profile.path,
                    mnc: profile.mnc,
                    ok: true, skipped: false,
                    detail: "MNC \(profile.mnc) 已写入 · 文件锁\(single.fileLocked ? "成功" : "未生效")"
                ))
            } catch {
                fileStatuses.append(IPCCBatchFileStatus(
                    name: profile.displayName, path: profile.path, mnc: profile.mnc,
                    ok: false, skipped: false, detail: error.localizedDescription
                ))
            }
        }

        // 所有文件处理完，统一锁一次四个共享目录
        let dirStatuses = lockCarrierDirectories()
        _ = anyFileLocked

        let success = fileStatuses.filter { $0.ok }.count
        return IPCCLockAllResult(
            files: fileStatuses,
            successCount: success,
            totalCount: fileStatuses.filter { !$0.skipped }.count,
            directoryStatuses: dirStatuses
        )
    }

    /// 对单个文件写入 IMS 并锁定文件本身（不含四目录操作），供 lockAll 复用。
    private func lockOneFile(plistPath: String, mnc: String) throws -> (fileLocked: Bool, writtenKeys: [String]) {
        let grant = AccessManager.shared.provider.ensureAccess(for: plistPath, force: true)
        let grantDiag = "route=\(grant.route) token=\(grant.tokenClass) writable=\(grant.writable) detail=\(grant.detail)"
        if !grant.ok || grant.tokenClass == "none" {
            if grant.detail.contains("carrier bookmark") || grant.detail.contains("no carrier") {
                throw IPCCLockError.writeFailed(
                    "设备缺少提权所需的 iCloud Drive 引子，无法授权。请先在「设置 → 顶部Apple ID → iCloud → 启用 iCloud Drive」，然后重启本 App 再试。授权: " + grantDiag
                )
            }
            throw IPCCLockError.writeFailed("未能获得文件授权。授权: " + grantDiag)
        }
        if !grant.writable && grant.tokenClass == "read" {
            throw IPCCLockError.writeFailed("系统只授予了只读权限，无法写入。授权: " + grantDiag)
        }

        let data = try fs.readDataPOSIX(at: plistPath)
        try? fs.setLocked(false, at: plistPath)

        // 每个文件独立备份（已有备份则不覆盖，保留最初状态）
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

        let written = writeIMSKeys(in: &root, mnc: mnc)
        let domain = written.domain

        let outFormat: PropertyListSerialization.PropertyListFormat = (format == .binary) ? .binary : .xml
        let outData = try PropertyListSerialization.data(fromPropertyList: root, format: outFormat, options: 0)
        do {
            try fs.writeDataPOSIX(outData, to: plistPath)
        } catch {
            throw IPCCLockError.writeFailed(error.localizedDescription + " | 授权: " + grantDiag)
        }

        var fileLocked = false
        do {
            try fs.setLocked(true, at: plistPath)
            fileLocked = true
        } catch {
            // 文件锁失败不算写键失败，IMS 仍已写入
        }

        return (fileLocked, written.lines)
    }

    // MARK: - Carrier Bundles 四目录锁定 / 解锁

    /// 锁定 BundleLinks / ICCIDCache / Library / Overlay 四个目录
    @discardableResult
    func lockCarrierDirectories() -> [CarrierDirLockStatus] {
        setCarrierDirectoriesLocked(true)
    }

    /// 解锁上述四个目录（还原前必须先调用，否则 Overlay 锁着可能写不进 plist）
    @discardableResult
    func unlockCarrierDirectories() -> [CarrierDirLockStatus] {
        setCarrierDirectoriesLocked(false)
    }

    private func setCarrierDirectoriesLocked(_ locked: Bool) -> [CarrierDirLockStatus] {
        var result: [CarrierDirLockStatus] = []
        for item in carrierDirs {
            guard fs.exists(item.path) else {
                result.append(CarrierDirLockStatus(
                    name: item.name, path: item.path, ok: false, detail: "目录不存在（已跳过）"
                ))
                continue
            }

            let grant = AccessManager.shared.provider.ensureAccess(for: item.path, force: true)
            let diag = "route=\(grant.route) token=\(grant.tokenClass) writable=\(grant.writable) detail=\(grant.detail)"
            guard grant.ok, grant.tokenClass != "none" else {
                result.append(CarrierDirLockStatus(
                    name: item.name, path: item.path, ok: false, detail: "授权失败：\(diag)"
                ))
                continue
            }

            do {
                try fs.setLocked(locked, at: item.path)
                // 回读 flags 验证，避免 chflags 返回成功但实际没生效
                let current = try fs.flags(at: item.path)
                let flagOn = (current & UInt32(FileFlags.userImmutable)) != 0
                let ok = locked ? flagOn : !flagOn
                result.append(CarrierDirLockStatus(
                    name: item.name,
                    path: item.path,
                    ok: ok,
                    detail: ok
                        ? (locked ? "UF_IMMUTABLE 已生效" : "UF_IMMUTABLE 已清除")
                        : (locked ? "chflags 返回成功但标志未生效" : "chflags 返回成功但标志仍存在")
                ))
            } catch {
                result.append(CarrierDirLockStatus(
                    name: item.name,
                    path: item.path,
                    ok: false,
                    detail: "\(locked ? "锁定" : "解锁")失败：\(error.localizedDescription) | 授权：\(diag)"
                ))
            }
        }
        return result
    }

    // MARK: - 一键还原

    /// 还原到锁定前的状态：解除四个目录 + 配置文件锁定，再写回原始 plist（或移除 IMS 键）
    func restore(plistPath: String) throws -> IPCCRestoreResult {
        _ = AccessManager.shared.provider.ensureAccess(for: plistPath, force: true)

        let bundleDir = (plistPath as NSString).deletingLastPathComponent
        _ = AccessManager.shared.provider.ensureAccess(for: bundleDir)

        // 1. 先解除 Carrier Bundles 下四个目录的不可变标志（否则 Overlay 里写不进 plist）
        let dirStatuses = unlockCarrierDirectories()

        // 2. 再解除配置文件本身的不可变标志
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
            // 正确层级：清除 IMSConfig → SIM 里的三键
            if var imsConfig = root["IMSConfig"] as? [String: Any],
               var sim = imsConfig["SIM"] as? [String: Any] {
                sim.removeValue(forKey: "CarrierDomain")
                sim.removeValue(forKey: "impiFormat")
                sim.removeValue(forKey: "impuFormat")
                imsConfig["SIM"] = sim
                root["IMSConfig"] = imsConfig
            }
            // 兼容清理：旧版本误写到根层级的键（含拼错的 implFormat）
            root.removeValue(forKey: "CarrierDomain")
            root.removeValue(forKey: "implFormat")
            root.removeValue(forKey: "impiFormat")
            root.removeValue(forKey: "impuFormat")
            let outFormat: PropertyListSerialization.PropertyListFormat = (format == .binary) ? .binary : .xml
            let outData = try PropertyListSerialization.data(fromPropertyList: root, format: outFormat, options: 0)
            try fs.writeDataPOSIX(outData, to: plistPath)
        }

        // 3. 删除备份，避免下次误用旧状态
        if hasBackup { try? FileManager.default.removeItem(at: backupURL) }

        return IPCCRestoreResult(
            plistPath: plistPath,
            restoredFromBackup: hasBackup,
            unlocked: true,
            directoryStatuses: dirStatuses
        )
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
