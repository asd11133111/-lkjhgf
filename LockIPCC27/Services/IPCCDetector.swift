//
//  IPCCDetector.swift
//  UnlockedIPCC
//
//  自动检测当前设备的 carrier 配置文件：
//    扫描 /private/var/mobile/Library/Carrier Bundles/Overlay/
//    解析文件名 device+carrier+<MNC>+<板号>+<版本>.plist
//    从中还原出 MNC、板号、运营商版本，并按版本排序给出候选。
//
//  为什么不用 CoreTelephony 识别 SIM？
//    CTCarrier 自 iOS 16.4 SDK 起对 App 返回固定占位值（carrierName "--"、
//    MNC 65535），运营商版本与板号更没有公开 API。因此改为「读实际文件名」——
//    文件名本身就带 MNC / 板号 / 版本，最可靠。
//
//  前提：hotd0g 已对该目录授权（grant），否则列目录会失败。
//

import Foundation

/// 从文件名解析出的一个 carrier 配置文件候选
struct CarrierProfile: Identifiable, Hashable {
    let path: String          // 完整路径
    let name: String          // 文件名
    let mnc: String           // 运营商 MNC，如 001
    let board: String         // 机型板号，如 D74
    let version: String       // 运营商版本，如 64.0
    let isDefault: Bool       // 是否为 Default 兜底文件
    var inUseSlot: Int?       // 当前被 BundleLinks 指向、正在使用的卡位（1 / 2），识别不到为 nil

    var id: String { path }

    /// 展示名，例如「联通 46001 · D74 · 64.0」
    var displayName: String {
        if isDefault { return "Default 兜底 · \(board) · \(version)" }
        return "46\(mnc) · \(board) · \(version)"
    }

    /// 用于排序的版本号数值（64.0 → 6400），无法解析则为 0
    var versionNumber: Int {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard let major = parts.first else { return 0 }
        let minor = parts.count > 1 ? parts[1] : 0
        return major * 1000 + minor
    }
}

enum IPCCDetectError: LocalizedError {
    case accessDenied(String)
    case noCarrierFile(String)

    var errorDescription: String? {
        switch self {
        case .accessDenied(let p):   return "无法访问目录（授权可能失败）：\(p)"
        case .noCarrierFile(let p):  return "该目录下没有找到 carrier 配置文件：\(p)"
        }
    }
}

final class IPCCDetector {
    static let shared = IPCCDetector()

    /// Overlay 目录（用户分区，OTA/iTunes 更新产生的配置在这里）
    let overlayDir = "/private/var/mobile/Library/Carrier Bundles/Overlay"

    /// 扫描并解析所有 carrier 配置文件，按运营商版本从新到旧排序
    /// - Returns: 候选列表（每个都是完整路径，可直接用于 lock）
    func detect() throws -> [CarrierProfile] {
        let fs = FileSystemService.shared
        _ = AccessManager.shared.provider.ensureAccess(for: overlayDir)

        let items: [FSItem]
        do {
            items = try fs.listDirectory(at: overlayDir)
        } catch {
            throw IPCCDetectError.accessDenied(overlayDir)
        }

        var profiles = items.compactMap { item -> CarrierProfile? in
            guard !item.isDirectory, item.name.hasPrefix("device+carrier+"),
                  item.name.hasSuffix(".plist") else { return nil }
            return parse(fileName: item.name, path: item.path)
        }

        guard !profiles.isEmpty else {
            throw IPCCDetectError.noCarrierFile(overlayDir)
        }

        // 读取 BundleLinks 的符号链接，标记当前卡 1 / 卡 2 正在用哪个配置
        markActiveSlots(in: &profiles)

        // Default 兜底排在最后；在用卡槽优先；其余按版本号从高到低
        return profiles.sorted {
            if $0.inUseSlot != nil && $1.inUseSlot == nil { return true }
            if $0.inUseSlot == nil && $1.inUseSlot != nil { return false }
            if $0.isDefault != $1.isDefault { return !$0.isDefault }
            return $0.versionNumber > $1.versionNumber
        }
    }

    /// BundleLinks 目录：iOS 用这里的符号链接指向各卡槽当前生效的 carrier bundle。
    /// 实测结构：/private/var/mobile/Library/Carrier Bundles/BundleLinks
    ///   Carrier1Bundle.bundle -> /System/Library/Carrier Bundles/iPhone/46002
    ///   Carrier2Bundle.bundle -> /System/Library/Carrier Bundles/iPhone/46011
    /// 同时兼容放在 Overlay/BundleLinks 下的旧结构。取第一个能列出的目录。
    private let bundleLinksDirs = [
        "/private/var/mobile/Library/Carrier Bundles/BundleLinks",
        "/private/var/mobile/Library/Carrier Bundles/Overlay/BundleLinks"
    ]

    /// 从符号链接名识别卡位。真实名字是 Carrier1Bundle.bundle / Carrier2Bundle.bundle，
    /// 同时兼容若干历史命名。OperatorNBundle 是"上一个运营商"记录，刻意不认。
    private func slot(ofLinkName name: String) -> Int? {
        let n = name.lowercased()
        if n.hasPrefix("carrier1") { return 1 }
        if n.hasPrefix("carrier2") { return 2 }
        return nil
    }

    /// 读取符号链接目标，给命中的候选打上 inUseSlot。
    /// 目标形如 .../iPhone/46002（纯 5 位 46+MNC），直接提取后三位 MNC 精确匹配，
    /// 不依赖板号 / 版本 / 文件名。任何一步失败都静默跳过——这是增强提示。
    private func markActiveSlots(in profiles: inout [CarrierProfile]) {
        let fs = FileSystemService.shared

        // 取第一个能列出、且确实含 carrier 链接的目录
        var links: [FSItem] = []
        for dir in bundleLinksDirs {
            _ = AccessManager.shared.provider.ensureAccess(for: dir)
            if let items = try? fs.listDirectory(at: dir),
               items.contains(where: { $0.isSymlink && slot(ofLinkName: $0.name) != nil }) {
                links = items
                break
            }
        }
        guard !links.isEmpty else { return }

        for link in links where link.isSymlink {
            guard let s = slot(ofLinkName: link.name) else { continue }
            guard let target = fs.readSymlink(at: link.path) else { continue }

            // 从目标路径提取 MNC：优先匹配末尾的 460xx / 46xxx 数字段
            let digits = target.components(separatedBy: CharacterSet.decimalDigits.inverted)
                .filter { $0.count >= 3 }
            var matchedMNC: String?
            for d in digits where d.hasPrefix("46") && d.count >= 5 {
                matchedMNC = String(d.suffix(3))
                break
            }

            var matchedIdx: Int?
            if let mnc = matchedMNC {
                matchedIdx = profiles.firstIndex { $0.mnc == mnc && $0.inUseSlot == nil }
            }
            // 兜底：文件名包含匹配（兼容目标是 device+carrier+... 长文件名的版本）
            if matchedIdx == nil {
                let targetName = (target as NSString).lastPathComponent
                matchedIdx = profiles.firstIndex {
                    $0.inUseSlot == nil && (!targetName.isEmpty && targetName.contains($0.name))
                }
            }
            if let idx = matchedIdx {
                profiles[idx].inUseSlot = s
            }
        }
    }

    /// 排障诊断：导出 BundleLinks / 在用卡槽识别相关的原始信息，供定位问题。
    /// 覆盖多个可能的路径，兼容不同 iOS 版本的结构差异。纯只读，不影响功能。
    func diagnostics() -> String {
        let fs = FileSystemService.shared
        var out: [String] = ["=== IPCC 检测诊断 ==="]

        let candidates = [
            "/private/var/mobile/Library/Carrier Bundles",
            overlayDir,
            "/private/var/mobile/Library/Carrier Bundles/BundleLinks",
            "/private/var/mobile/Library/Carrier Bundles/Overlay/BundleLinks"
        ]
        var seen = Set<String>()
        for path in candidates {
            guard seen.insert(path).inserted else { continue }
            out.append("")
            out.append("[\(path)]")
            _ = AccessManager.shared.provider.ensureAccess(for: path)
            do {
                let items = try fs.listDirectory(at: path)
                out.append("条目数：\(items.count)")
                for item in items.prefix(80) {
                    // Overlay 下 carrier plist 很多，诊断只列非 carrier 项（链接通常在其中）
                    if path == overlayDir && item.name.hasPrefix("device+carrier+") { continue }
                    let kind = item.isSymlink ? "链接" : (item.isDirectory ? "目录" : "文件")
                    var line = "  \(kind) \(item.name)"
                    if item.isSymlink {
                        if let target = fs.readSymlink(at: item.path) {
                            line += "  =>  \(target)"
                        } else {
                            line += "  =>  readlink失败(\(String(cString: strerror(errno))))"
                        }
                    }
                    out.append(line)
                }
            } catch {
                out.append("  列出失败：\(error.localizedDescription)")
            }
        }
        return out.joined(separator: "\n")
    }

    /// 解析文件名：device+carrier+46001+D74+64.0.plist
    /// 兼容带 g 后缀的板号（如 D53g...）以及多段字段
    private func parse(fileName: String, path: String) -> CarrierProfile? {
        let core = (fileName as NSString).deletingPathExtension      // device+carrier+46001+D74+64.0
        let parts = core.split(separator: "+").map(String.init)
        // parts: [device, carrier, MNC, board, version] 或更长
        guard parts.count >= 5 else { return nil }

        let mncRaw = parts[2]                 // 46001 或 Default
        let board = parts[3]                  // D74 / D53gxxxx
        let version = parts[4]                // 64.0
        let isDefault = (mncRaw == "Default")

        let mnc: String
        if isDefault {
            mnc = ""
        } else if mncRaw.count >= 3 {
            mnc = String(mncRaw.suffix(3))    // 46001 → 001
        } else {
            mnc = mncRaw
        }

        return CarrierProfile(
            path: path,
            name: fileName,
            mnc: mnc,
            board: board,
            version: version,
            isDefault: isDefault,
            inUseSlot: nil
        )
    }
}
