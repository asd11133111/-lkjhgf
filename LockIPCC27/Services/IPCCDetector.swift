//
//  IPCCDetector.swift
//  LockIPCC27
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

        let profiles = items.compactMap { item -> CarrierProfile? in
            guard !item.isDirectory, item.name.hasPrefix("device+carrier+"),
                  item.name.hasSuffix(".plist") else { return nil }
            return parse(fileName: item.name, path: item.path)
        }

        guard !profiles.isEmpty else {
            throw IPCCDetectError.noCarrierFile(overlayDir)
        }

        // Default 兜底排在最后；其余按版本号从高到低
        return profiles.sorted {
            if $0.isDefault != $1.isDefault { return !$0.isDefault }
            return $0.versionNumber > $1.versionNumber
        }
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
            isDefault: isDefault
        )
    }
}
