//
//  FSItem.swift
//  UnlockedIPCC
//
//  文件/目录条目模型。对应原 App 中的 FSItem。
//

import Foundation

/// 表示文件系统中的一个条目（文件 / 目录 / 符号链接）
struct FSItem: Identifiable, Hashable {
    /// 完整路径（数据卷上的路径，例如 /private/var/mobile/Library/...）
    let path: String
    /// 文件名（路径最后一段）
    let name: String
    let isDirectory: Bool
    let isSymlink: Bool
    let size: Int64
    /// POSIX 权限位（mode_t）
    let mode: UInt32
    /// BSD 文件标志（chflags 使用的 flags）
    let flags: UInt32
    let modificationDate: Date?

    var id: String { path }

    /// 是否被 chflags 锁定（UF_IMMUTABLE / SF_IMMUTABLE）
    var isLocked: Bool {
        let immutable: UInt32 = FileFlags.userImmutable | FileFlags.systemImmutable
        return (flags & immutable) != 0
    }

    /// 八进制权限字符串，例如 "0644"
    var octalMode: String {
        String(format: "%04o", mode & 0o7777)
    }

    /// 符号化权限字符串，例如 "-rw-r--r--"
    var symbolicMode: String {
        var chars = [Character]()
        chars.append(isSymlink ? "l" : (isDirectory ? "d" : "-"))
        // owner
        chars.append((mode & 0o400) != 0 ? "r" : "-")
        chars.append((mode & 0o200) != 0 ? "w" : "-")
        chars.append((mode & 0o100) != 0 ? "x" : "-")
        // group
        chars.append((mode & 0o040) != 0 ? "r" : "-")
        chars.append((mode & 0o020) != 0 ? "w" : "-")
        chars.append((mode & 0o010) != 0 ? "x" : "-")
        // others
        chars.append((mode & 0o004) != 0 ? "r" : "-")
        chars.append((mode & 0o002) != 0 ? "w" : "-")
        chars.append((mode & 0o001) != 0 ? "x" : "-")
        return String(chars)
    }

    var displaySize: String {
        if isDirectory { return "—" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    /// 从 POSIX stat 结果构造
    static func from(stat s: stat, path: String) -> FSItem {
        let name = (path as NSString).lastPathComponent
        let mode = UInt32(s.st_mode)
        let isDir = (mode & FileFlags.typeMask) == FileFlags.directory
        let isLink = (mode & FileFlags.typeMask) == FileFlags.symlink
        let date = Date(timeIntervalSince1970: TimeInterval(s.st_mtimespec.tv_sec))
        return FSItem(
            path: path,
            name: name.isEmpty ? path : name,
            isDirectory: isDir,
            isSymlink: isLink,
            size: Int64(s.st_size),
            mode: mode,
            flags: s.st_flags,
            modificationDate: date
        )
    }
}

/// BSD chflags 常量（iOS/Darwin）
enum FileFlags {
    static let typeMask:     UInt32 = 0o170000
    static let directory:    UInt32 = 0o040000
    static let symlink:      UInt32 = 0o120000

    // 用户可设置的 flags
    static let userImmutable:   UInt32 = 0x00000002   // UF_IMMUTABLE
    static let userAppend:      UInt32 = 0x00000004   // UF_APPEND
    static let userHidden:      UInt32 = 0x00008000   // UF_HIDDEN

    // 系统 flags（通常需要 root / 特权）
    static let systemImmutable: UInt32 = 0x00020000   // SF_IMMUTABLE
    static let systemAppend:    UInt32 = 0x00040000   // SF_APPEND

    static let immutableMask: UInt32 = userImmutable | systemImmutable
}
