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

/// Carrier Bundles 下单个条目的真实锁定状态（用于界面逐项核查是否已锁成功）
struct CarrierDirLockDetail: Identifiable {
    let name: String
    let path: String
    let isDirectory: Bool
    let locked: Bool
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

    /// Carrier Bundles 根目录：一键锁定时把其下【所有】子目录和文件都加只读锁
    private let carrierBundleRoot = "/private/var/mobile/Library/Carrier Bundles"

    /// 递归收集 Carrier Bundles 下所有可加锁条目（普通目录 + 普通文件）。
    /// ★ 跳过符号链接：Darwin 的 chflags 会跟随链接，若链接指向系统只读区
    ///   （如 BundleLinks/Carrier1Bundle.bundle → /System/...），会失败甚至误改系统文件。
    ///   锁住其所在的父目录即可阻止链接被增删，效果等价且安全。
    private func collectCarrierBundleItems() -> [FSItem] {
        var result: [FSItem] = []
        func walk(_ dirPath: String) {
            guard let entries = try? fs.listDirectory(at: dirPath) else { return }
            for item in entries {
                if item.isSymlink { continue }
                result.append(item)
                if item.isDirectory { walk(item.path) }
            }
        }
        walk(carrierBundleRoot)
        return result
    }

    /// 供界面读取真实锁定状态：Carrier Bundles 下当前可见的全部可锁条目路径
    var carrierDirectoryPaths: [String] {
        collectCarrierBundleItems().map { $0.path }
    }

    /// 读取某个路径当前是否带 UF_IMMUTABLE（用户级不可变）标志
    func isUserImmutable(at path: String) -> Bool {
        guard let flags = try? fs.flags(at: path) else { return false }
        return (flags & UInt32(FileFlags.userImmutable)) != 0
    }

    /// 从文件系统回读当前锁定状态，用于 App 启动 / 操作后刷新界面顶部状态灯
    func currentLockStatus(plistPath: String?) -> (fileLocked: Bool, dirLockedCount: Int, dirTotal: Int) {
        let fileLocked = plistPath.map { isUserImmutable(at: $0) } ?? false
        let paths = carrierDirectoryPaths
        let dirLockedCount = paths.filter { isUserImmutable(at: $0) }.count
        return (fileLocked, dirLockedCount, paths.count)
    }

    /// 逐项回读 Carrier Bundles 下所有可锁条目的真实锁定状态。
    /// 供界面列表展示每个目录 / 文件的「已锁 / 未锁」，让用户确认锁定是否成功。
    /// 与加锁逻辑共用 collectCarrierBundleItems()，因此同样跳过符号链接、口径一致。
    func directoryLockDetails() -> [CarrierDirLockDetail] {
        collectCarrierBundleItems().map { item in
            CarrierDirLockDetail(
                name: item.name,
                path: item.path,
                isDirectory: item.isDirectory,
                locked: isUserImmutable(at: item.path)
            )
        }
    }

    /// v20 模式：判断某个卡槽是否已按 v20 锁定——即 BundleLinks 链接已指向 QPE/Default.bundle。
    func isV20Locked(slot: Int) -> Bool {
        let linkPath = bundleLinksDir + "/Carrier\(slot)Bundle.bundle"
        guard let target = fs.readSymlink(at: linkPath) else { return false }
        return target.contains("QPE/Default.bundle") || target.contains(qpeDir)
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

    // MARK: - 保守模式（对齐演示视频手搓做法，当前默认使用）
    //
    //  实测结论：v20 的「整份替换 carrier 配置 + 把 BundleLinks 符号链接重指向
    //  QPE/Default.bundle」会破坏运营商识别，导致【完全打不了电话】；用户还原后
    //  通话恢复，已证实根源就在这一步。因此默认改回最小做法：
    //   1. 只在【当前真正生效、自动检测到的那份 carrier plist】里加 IMSConfig→SIM 三键；
    //   2. 只锁这一个文件本身（UF_IMMUTABLE）防 OTA 覆盖；
    //   3. ★ 不整份替换、不改符号链接、不锁四个目录 —— 保证通话不受影响。
    //  这三个键只管高清语音注册，不动识别 / APN / 频段，所以不会影响通话。

    /// 保守模式一键锁：只加三键 + 只锁目标文件本身，返回与旧版一致的结果结构。
    func lockSafe(plistPath: String, mnc: String) throws -> IPCCLockResult {
        // 已锁：此前已写入，immutable 文件只能拿只读授权，跳过重复写入，避免误报失败
        if isUserImmutable(at: plistPath) {
            let bundleDir = (plistPath as NSString).deletingLastPathComponent
            return IPCCLockResult(
                plistPath: plistPath, bundleDir: bundleDir,
                writtenKeys: ["IMS 代码此前已写入，本次跳过重复写入"],
                fileLocked: true, locked: true, warning: nil, directoryStatuses: []
            )
        }

        // 授权目标文件本身（绕过目录 token，写入需要该文件 inode 的可写 extension）
        let grant = AccessManager.shared.provider.ensureAccess(for: plistPath, force: true)
        let grantDiag = "route=\(grant.route) token=\(grant.tokenClass) writable=\(grant.writable) detail=\(grant.detail)"
        if !grant.ok || grant.tokenClass == "none" {
            if grant.detail.contains("carrier bookmark") || grant.detail.contains("no carrier") {
                throw IPCCLockError.writeFailed(
                    "设备缺少提权所需的 iCloud Drive 引子。请到「设置 → Apple ID → iCloud → 启用 iCloud Drive」，然后重启本 App 再试。授权: " + grantDiag
                )
            }
            throw IPCCLockError.writeFailed("未能获得文件授权。授权: " + grantDiag)
        }
        if !grant.writable && grant.tokenClass == "read" {
            throw IPCCLockError.writeFailed("系统只授予了只读权限，无法写入。授权: " + grantDiag)
        }

        let data = try fs.readDataPOSIX(at: plistPath)
        try? fs.setLocked(false, at: plistPath)

        // 备份原始文件（已有则不覆盖，保留最初状态）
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
        let outFormat: PropertyListSerialization.PropertyListFormat = (format == .binary) ? .binary : .xml
        let outData = try PropertyListSerialization.data(fromPropertyList: root, format: outFormat, options: 0)
        do {
            try fs.writeDataPOSIX(outData, to: plistPath)
        } catch {
            throw IPCCLockError.writeFailed(error.localizedDescription + " | 授权: " + grantDiag)
        }

        // 只锁这一个文件本身；不动符号链接，不锁四个目录
        var fileLocked = false
        do {
            try fs.setLocked(true, at: plistPath)
            fileLocked = true
        } catch {
            // 文件锁失败不算写键失败，IMS 仍已写入，通话不受影响
        }

        let warning = fileLocked ? nil :
            "IMS 注册键已写入成功，但文件只读锁因 iOS 权限未生效。通话不受影响；重启后高清语音仍可生效，OTA 后需重新锁定。"
        return IPCCLockResult(
            plistPath: plistPath,
            bundleDir: (plistPath as NSString).deletingLastPathComponent,
            writtenKeys: written.lines,
            fileLocked: fileLocked,
            locked: fileLocked,
            warning: warning,
            directoryStatuses: []
        )
    }

    // MARK: - v20 对齐模式（复刻 LockIPCC27 v2.0 的 IPCCUpdateAllOverlays 行为，已弃用为默认）
    //
    //  从官方 v2.0 IPA 逆向确认的真实流程（与旧版"只加三键"不同）：
    //   1. 入参 slot(1/2) + mccmnc(5 位数字，如 46011)；校验 slot、mccmnc 长度=5 且全数字。
    //   2. mcc = 前 3 位(460)，mnc = 第 3 位起(011，3 位)；域名 ims.mnc<mnc>.mcc<mcc>.3gppnetwork.org。
    //   3. BundleLinks 下 Carrier{slot}Bundle.bundle 是符号链接，指向当前生效的 carrier bundle。
    //   4. 把 App 内置 Default.bundle(carrier.plist) 整份复制到
    //      Carrier Bundles/QPE/Default.bundle/carrier.plist（qpeCopy）。
    //   5. 在复制出的 carrier.plist 里写 IMSConfig → SIM 三键（整份替换，不是只改原文件）。
    //   6. 把 Carrier{slot}Bundle.bundle 链接重指向 QPE/Default.bundle（defaultLink / ReplaceSymlink）。
    //   7. chmod 0755（锁定）；unlock 时恢复 0755。
    //  内置模板带完整 VoLTE 基础设施（ShowVolteSwitch / Signaling.Preconditions /
    //  iRatPolicies.PreferredTechnology=ims），这是"只加三键"版缺失、导致高清语音出不来的关键。

    /// v20 对齐模式一键锁结果
    struct V20Result {
        let slot: Int
        let mccmnc: String
        let mcc: String
        let mnc: String
        let domain: String
        let steps: [String]        // 每一步的执行记录（用于结果展示）
        let ok: Bool
        let detail: String
    }

    private let carrierBundlesRoot = "/private/var/mobile/Library/Carrier Bundles"
    private var bundleLinksDir: String { carrierBundlesRoot + "/BundleLinks" }
    private var overlayDirV20: String { carrierBundlesRoot + "/Overlay" }
    private var qpeDir: String { carrierBundlesRoot + "/QPE" }

    /// v20 模式：按卡槽 + 5 位 mccmnc 整份替换 carrier 配置并写 IMS 键。
    /// - Parameters:
    ///   - slot: 1 或 2
    ///   - mccmnc: 5 位数字，如 "46011"（电信）、"46001"（联通）、"46000"（移动）
    func lockV20(slot: Int, mccmnc: String) -> V20Result {
        var steps: [String] = []
        func fail(_ msg: String) -> V20Result {
            V20Result(slot: slot, mccmnc: mccmnc, mcc: "", mnc: "", domain: "",
                      steps: steps, ok: false, detail: msg)
        }

        // 1. 校验入参（对齐 v20 的 "slot must be 1 or 2" / "mccmnc must be 5 digits"）
        guard slot == 1 || slot == 2 else {
            return fail("卡槽必须是 1 或 2（v20: slot must be 1 or 2）")
        }
        guard mccmnc.count == 5, mccmnc.allSatisfy({ $0.isNumber }) else {
            return fail("MCC+MNC 必须是 5 位数字，例如 46011（v20: mccmnc must be 5 digits）")
        }

        let mcc = String(mccmnc.prefix(3))    // 460
        let mnc = String(mccmnc.dropFirst(2))  // 011（从第 3 位起到末尾，3 位）
        let domain = "ims.mnc\(mnc).mcc\(mcc).3gppnetwork.org"
        steps.append("入参：卡\(slot) · PLMN \(mccmnc) → mcc=\(mcc) mnc=\(mnc)")
        steps.append("IMS 域名：\(domain)")

        // 2. 提权：对 Carrier Bundles 根、BundleLinks、Overlay、QPE 分别授权
        for p in [carrierBundlesRoot, bundleLinksDir, overlayDirV20, qpeDir] {
            let g = AccessManager.shared.provider.ensureAccess(for: p, force: true)
            steps.append("授权 \(URL(fileURLWithPath: p).lastPathComponent)：\(g.ok ? "OK(\(g.tokenClass))" : "失败(\(g.detail))")")
        }

        // 3. qpeCopy：创建 QPE/Default.bundle，把内置 carrier.plist 整份写进去
        let qpeBundle = qpeDir + "/Default.bundle"
        do {
            try fs.createDirectory(at: qpeDir)
            try fs.createDirectory(at: qpeBundle)
            steps.append("准备目录：QPE/Default.bundle")
        } catch {
            steps.append("准备 QPE 目录：\(error.localizedDescription)（可能已存在，继续）")
        }

        guard let templateURL = Bundle.main.url(forResource: "carrier_template", withExtension: "plist"),
              let templateData = try? Data(contentsOf: templateURL) else {
            return fail("找不到内置 carrier 模板（carrier_template.plist）")
        }
        let targetPlist = qpeBundle + "/carrier.plist"
        do {
            try fs.copyFile(from: templateURL.path, to: targetPlist)
            steps.append("复制内置 carrier.plist → QPE/Default.bundle/carrier.plist（整份替换）")
        } catch {
            return fail("复制 carrier 模板失败：\(error.localizedDescription)")
        }

        // 4. 在整份模板上写 IMSConfig → SIM 三键（保留模板其他内容）
        do {
            let data = try fs.readDataPOSIX(at: targetPlist)
            var format = PropertyListSerialization.PropertyListFormat.xml
            let obj = try PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: &format)
            guard var root = obj as? [String: Any] else {
                return fail("carrier.plist 不是合法字典")
            }
            var imsConfig = root["IMSConfig"] as? [String: Any] ?? [:]
            var sim = imsConfig["SIM"] as? [String: Any] ?? [:]
            sim["CarrierDomain"] = domain
            sim["impiFormat"] = "imsi@carrierDomain"
            sim["impuFormat"] = "imsi@carrierDomain"
            imsConfig["SIM"] = sim
            root["IMSConfig"] = imsConfig
            let outFmt: PropertyListSerialization.PropertyListFormat = (format == .binary) ? .binary : .xml
            let outData = try PropertyListSerialization.data(fromPropertyList: root, format: outFmt, options: 0)
            try fs.writeDataPOSIX(outData, to: targetPlist)
            steps.append("写入 IMSConfig → SIM：CarrierDomain=\(domain)")
            steps.append("  impiFormat / impuFormat = imsi@carrierDomain")
        } catch {
            return fail("写 IMS 键失败：\(error.localizedDescription)")
        }

        // 5. defaultLink：把 BundleLinks/Carrier{slot}Bundle.bundle 重指向 QPE/Default.bundle
        let linkName = "Carrier\(slot)Bundle.bundle"
        let linkPath = bundleLinksDir + "/" + linkName
        let existed = fs.exists(linkPath)
        let oldTarget = fs.readSymlink(at: linkPath)
        do {
            if existed {
                // 备份原链接目标，供还原
                let burl = backupURL(for: linkPath)
                if !FileManager.default.fileExists(atPath: burl.path) {
                    let b = LinkBackup(path: linkPath, previousTarget: oldTarget, createdAt: Date())
                    try? JSONEncoder().encode(b).write(to: burl, options: .atomic)
                }
            }
            try fs.replaceSymlink(target: qpeBundle, at: linkPath)
            steps.append("\(linkName) → \(qpeBundle)" + (existed ? "（原指向 \(oldTarget ?? "?")，已备份）" : "（新建）"))
        } catch {
            steps.append("重指向 \(linkName) 失败：\(error.localizedDescription)（不影响 IMS 键写入）")
        }

        // 6. chmod 0755（对齐 v20 的 IPCC: slot locked / 0755 权限）
        do {
            try fs.setMode(octal: "0755", at: qpeBundle)
            steps.append("权限：\(qpeBundle) → 0755")
        } catch {
            steps.append("chmod 0755：\(error.localizedDescription)（非致命）")
        }

        let detail = "卡\(slot) 已按 v20 方式锁定：整份 carrier 配置替换 + IMS 注册键写入 + 符号链接重指向。请重启设备生效。"
        return V20Result(slot: slot, mccmnc: mccmnc, mcc: mcc, mnc: mnc, domain: domain,
                         steps: steps, ok: true, detail: detail)
    }

    /// v20 模式还原：把 Carrier{slot}Bundle.bundle 恢复原链接，移除 QPE 里写入的 IMS 键。
    func restoreV20(slot: Int) -> V20Result {
        var steps: [String] = []
        let linkName = "Carrier\(slot)Bundle.bundle"
        let linkPath = bundleLinksDir + "/" + linkName
        let burl = backupURL(for: linkPath)

        // 1. 恢复符号链接
        if let bdata = try? Data(contentsOf: burl),
           let b = try? JSONDecoder().decode(LinkBackup.self, from: bdata) {
            if let old = b.previousTarget {
                do { try fs.replaceSymlink(target: old, at: linkPath)
                     steps.append("\(linkName) 已恢复原指向：\(old)") }
                catch { steps.append("恢复 \(linkName) 失败：\(error.localizedDescription)") }
            } else {
                // 原本不是链接：删掉现链接即可
                try? FileManager.default.removeItem(atPath: linkPath)
                steps.append("\(linkName) 为新建链接，已删除")
            }
            try? FileManager.default.removeItem(at: burl)
        } else {
            steps.append("未找到 \(linkName) 的链接备份，跳过链接恢复")
        }

        // 2. 清掉 QPE 模板里写入的 IMSConfig.SIM 三键
        let targetPlist = qpeDir + "/Default.bundle/carrier.plist"
        if fs.exists(targetPlist) {
            do {
                let data = try fs.readDataPOSIX(at: targetPlist)
                var format = PropertyListSerialization.PropertyListFormat.xml
                let obj = try PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: &format)
                guard var root = obj as? [String: Any] else { return V20Result(slot: slot, mccmnc: "", mcc: "", mnc: "", domain: "", steps: steps, ok: false, detail: "carrier.plist 非法") }
                if var ims = root["IMSConfig"] as? [String: Any], var sim = ims["SIM"] as? [String: Any] {
                    sim.removeValue(forKey: "CarrierDomain")
                    sim.removeValue(forKey: "impiFormat")
                    sim.removeValue(forKey: "impuFormat")
                    ims["SIM"] = sim
                    root["IMSConfig"] = ims
                }
                let outFmt: PropertyListSerialization.PropertyListFormat = (format == .binary) ? .binary : .xml
                let out = try PropertyListSerialization.data(fromPropertyList: root, format: outFmt, options: 0)
                try fs.writeDataPOSIX(out, to: targetPlist)
                steps.append("已移除 QPE carrier.plist 的 IMS 注册键")
            } catch {
                steps.append("清理 IMS 键失败：\(error.localizedDescription)")
            }
        }

        // 3. chmod 0755（对齐 v20 的 "permissions restored to 0755"）
        do {
            try fs.setMode(octal: "0755", at: qpeDir + "/Default.bundle")
            steps.append("权限恢复 0755")
        } catch { steps.append("chmod 0755：\(error.localizedDescription)") }

        return V20Result(slot: slot, mccmnc: "", mcc: "", mnc: "", domain: "",
                         steps: steps, ok: true, detail: "卡\(slot) 已按 v20 方式还原。请重启设备生效。")
    }

    /// 符号链接备份（用于 v20 还原）
    private struct LinkBackup: Codable {
        let path: String
        let previousTarget: String?
        let createdAt: Date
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
        let items = collectCarrierBundleItems()
        // 加锁时：先子后父（深层在前），避免父目录先不可变导致子项 chflags 失败
        // 解锁时：先父后子
        let ordered = items.sorted { a, b in
            let da = a.path.components(separatedBy: "/").count
            let db = b.path.components(separatedBy: "/").count
            return locked ? da > db : da < db
        }
        var result: [CarrierDirLockStatus] = []
        for item in ordered {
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
                        ? (locked ? "已锁定" : "已解锁")
                        : (locked ? "chflags 成功但标志未生效" : "chflags 成功但标志仍存在")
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
