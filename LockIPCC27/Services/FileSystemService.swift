//
//  FileSystemService.swift
//  UnlockedIPCC
//
//  文件系统操作封装：列举目录、stat、chflags 锁定/解锁、chmod、符号链接、读写。
//  对应原 App 中的底层文件管理能力。
//
//  说明：所有操作都通过 POSIX/Darwin API 完成。能否访问某个路径，取决于 App
//  运行时的权限环境（沙盒内 / 授权目录 / 越狱环境）。本服务本身不做提权。
//

import Foundation

#if canImport(Darwin)
import Darwin
#endif

// MARK: - 错误定义

enum FileSystemError: LocalizedError {
    case cannotList(String, Int32)
    case cannotStat(String, Int32)
    case operationFailed(String, String)
    case invalidOctal(String)

    var errorDescription: String? {
        switch self {
        case .cannotList(let path, let errno):
            return "无法列举目录 \(path)（errno \(errno)）"
        case .cannotStat(let path, let errno):
            return "无法读取文件属性 \(path)（errno \(errno)）"
        case .operationFailed(let op, let detail):
            return "\(op) 失败：\(detail)"
        case .invalidOctal(let input):
            return "无效的八进制权限：\(input)"
        }
    }
}

// MARK: - 服务

final class FileSystemService {

    /// 单例，便于各视图共享
    static let shared = FileSystemService()
    private init() {}

    // MARK: 授权钩子

    /// 在对任意路径做文件操作前调用：确保进程已持有该路径的 sandbox extension。
    /// 沙盒实现为空操作；hotd0g 实现会按需触发一次 grant。
    @discardableResult
    private func ensure(_ path: String) -> GrantResult {
        AccessManager.shared.provider.ensureAccess(for: path)
    }

    // MARK: 列举目录

    /// 返回指定目录下的条目列表（含 . 和 .. 会被过滤）
    func listDirectory(at path: String) throws -> [FSItem] {
        ensure(path)
        guard let dir = opendir(path) else {
            throw FileSystemError.cannotList(path, errno)
        }
        defer { closedir(dir) }

        var result: [FSItem] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { cptr in
                    String(cString: cptr)
                }
            }
            if name == "." || name == ".." { continue }

            let fullPath = (path as NSString).appendingPathComponent(name)
            if let item = statItem(at: fullPath) {
                result.append(item)
            }
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: 读取属性

    /// 用 lstat 读取条目属性（不跟随符号链接）
    func statItem(at path: String) -> FSItem? {
        ensure(path)
        var s = stat()
        guard lstat(path, &s) == 0 else { return nil }
        return FSItem.from(stat: s, path: path)
    }

    // MARK: chflags 锁定 / 解锁

    /// 设置或清除不可变标志（UF_IMMUTABLE / SF_IMMUTABLE）
    func setLocked(_ locked: Bool, at path: String) throws {
        ensure(path)
        var s = stat()
        guard lstat(path, &s) == 0 else {
            throw FileSystemError.cannotStat(path, errno)
        }
        var newFlags = s.st_flags
        if locked {
            // 只设置 UF_IMMUTABLE（用户级不可变，文件所有者可设）。
            // 绝不能设 SF_IMMUTABLE：那是系统级标志，仅 root 可设置，
            // mobile 进程调用 chflags 会被内核拒绝并返回 EPERM。
            newFlags |= UInt32(FileFlags.userImmutable)
        } else {
            // 解锁时把用户级 + 系统级都清掉（清理历史遗留标志）
            newFlags &= ~UInt32(FileFlags.immutableMask)
        }
        // 该 SDK 的 chflags 第二个参数为 UInt32（__uint32_t）
        guard chflags(path, newFlags) == 0 else {
            throw FileSystemError.operationFailed(locked ? "锁定" : "解锁", String(cString: strerror(errno)))
        }
    }

    /// 读取当前BSD flags
    func flags(at path: String) throws -> UInt32 {
        ensure(path)
        var s = stat()
        guard lstat(path, &s) == 0 else {
            throw FileSystemError.cannotStat(path, errno)
        }
        return s.st_flags
    }

    // MARK: chmod 权限

    /// 以八进制字符串设置权限，例如 "0644"
    func setMode(octal: String, at path: String) throws {
        ensure(path)
        guard let mode = mode_t(octal, radix: 8) else {
            throw FileSystemError.invalidOctal(octal)
        }
        guard chmod(path, mode) == 0 else {
            throw FileSystemError.operationFailed("修改权限", String(cString: strerror(errno)))
        }
    }

    // MARK: 符号链接

    /// 创建符号链接：linkPath 指向 targetPath
    func createSymlink(target targetPath: String, at linkPath: String) throws {
        ensure(linkPath)
        guard symlink(targetPath, linkPath) == 0 else {
            throw FileSystemError.operationFailed("创建符号链接", String(cString: strerror(errno)))
        }
    }

    /// 原子替换符号链接：先建临时链接再 rename 覆盖目标（对应 v20 的 IPCCReplaceSymlink）。
    /// rename 覆盖已存在的链接不会跟随目标，安全。
    func replaceSymlink(target targetPath: String, at linkPath: String) throws {
        ensure(linkPath)
        let tmp = linkPath + ".unlockedipcc.tmp"
        unlink(tmp) // 清理残留
        guard symlink(targetPath, tmp) == 0 else {
            throw FileSystemError.operationFailed("创建临时符号链接", String(cString: strerror(errno)))
        }
        guard Darwin.rename(tmp, linkPath) == 0 else {
            unlink(tmp)
            throw FileSystemError.operationFailed("替换符号链接", String(cString: strerror(errno)))
        }
    }

    /// 重命名 / 移动（对应 v20 的 rename / IPCCPrepareDir 中的改名操作）
    func rename(from src: String, to dst: String) throws {
        ensure(src)
        ensure(dst)
        guard Darwin.rename(src, dst) == 0 else {
            throw FileSystemError.operationFailed("重命名", String(cString: strerror(errno)))
        }
    }

    /// 创建目录（对应 v20 的 mkdir QPE）
    func createDirectory(at path: String) throws {
        ensure(path)
        guard mkdir(path, mode_t(0o755)) == 0 else {
            // EEXIST 视为成功
            if errno == EEXIST { return }
            throw FileSystemError.operationFailed("创建目录", String(cString: strerror(errno)))
        }
    }

    /// 复制单个文件（对应 v20 的 copy Default.bundle/carrier.plist）
    func copyFile(from src: String, to dst: String) throws {
        let data = try readDataPOSIX(at: src)
        // 目标存在时直接 POSIX 覆盖（不 O_CREAT，避免父目录权限问题）
        if exists(dst) {
            try writeDataPOSIX(data, to: dst)
        } else {
            // 目标不存在：用 Data.write 创建（调用方需保证父目录可写）
            ensure(dst)
            try data.write(to: URL(fileURLWithPath: dst))
        }
    }

    /// 读取符号链接指向的目标路径（不解析、不跟随），失败返回 nil。
    /// 用于识别 `BundleLinks/Carrier1Bundle` / `Carrier2Bundle` 当前指向哪个配置文件。
    func readSymlink(at path: String) -> String? {
        ensure(path)
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = buffer.withUnsafeMutableBufferPointer { buf -> Int in
            path.withCString { p in
                readlink(p, buf.baseAddress, buf.count)
            }
        }
        guard count > 0 else { return nil }
        buffer[count] = 0
        return String(cString: buffer)
    }

    // MARK: 读写文件

    func readData(at path: String) throws -> Data {
        ensure(path)
        guard let data = FileManager.default.contents(atPath: path) else {
            throw FileSystemError.operationFailed("读取文件", "路径 \(path) 不可读或为空")
        }
        return data
    }

    func writeData(_ data: Data, to path: String) throws {
        ensure(path)
        guard FileManager.default.createFile(atPath: path, contents: data) else {
            throw FileSystemError.operationFailed("写入文件", String(cString: strerror(errno)))
        }
    }

    /// POSIX 读取：对 hotd0g 授权目录必须用系统调用，Foundation API 会被沙盒拦截。
    func readDataPOSIX(at path: String) throws -> Data {
        ensure(path)
        let fd = path.withCString { open($0, O_RDONLY) }
        guard fd >= 0 else {
            throw FileSystemError.operationFailed("读取文件", String(cString: strerror(errno)))
        }
        defer { close(fd) }
        var result = Data()
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n: Int = buf.withUnsafeMutableBytes { raw in
                read(fd, raw.baseAddress, raw.count)
            }
            if n < 0 {
                throw FileSystemError.operationFailed("读取文件", String(cString: strerror(errno)))
            }
            if n == 0 { break }
            result.append(contentsOf: buf[0..<n])
        }
        return result
    }

    /// POSIX 写入：对已存在的文件原地覆盖，不创建、不替换。
    ///
    /// 关键：hotd0g 授予的是「单个 inode / 目录树」的 sandbox extension。
    /// `O_CREAT` 会额外要求对【父目录】的写权限，而 extension 只覆盖目标
    /// 文件本身，于是 open 返回 EPERM —— 这正是「读成功、写失败」的根因。
    /// 目标 plist 已被检测流程读到，必然存在，所以这里只用 O_WRONLY，
    /// 写完再用 ftruncate 截掉可能残留的旧字节（plist 变短时）。
    func writeDataPOSIX(_ data: Data, to path: String) throws {
        ensure(path)
        // 不带 O_CREAT：文件必须已经存在
        let fd = path.withCString { open($0, O_WRONLY) }
        guard fd >= 0 else {
            throw FileSystemError.operationFailed("写入文件(打开)", String(cString: strerror(errno)))
        }
        defer { close(fd) }
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let n = write(fd, base.advanced(by: offset), raw.count - offset)
                if n <= 0 {
                    throw FileSystemError.operationFailed(
                        "写入文件",
                        n < 0 ? String(cString: strerror(errno)) : "写入返回 0 字节"
                    )
                }
                offset += n
            }
        }
        // 新内容更短时截断，避免尾部残留旧的 plist 片段
        if ftruncate(fd, off_t(data.count)) != 0 {
            throw FileSystemError.operationFailed("截断文件", String(cString: strerror(errno)))
        }
    }

    /// 删除条目（文件或空目录）
    func remove(at path: String) throws {
        ensure(path)
        var s = stat()
        let isDir = (lstat(path, &s) == 0) && ((UInt32(s.st_mode) & FileFlags.typeMask) == FileFlags.directory)
        let ok = isDir ? rmdir(path) == 0 : unlink(path) == 0
        guard ok else {
            throw FileSystemError.operationFailed("删除", String(cString: strerror(errno)))
        }
    }

    // MARK: 辅助判断

    func exists(_ path: String) -> Bool {
        ensure(path)
        var s = stat()
        return lstat(path, &s) == 0
    }

    /// 是否为 plist（通过扩展名粗判）
    func isPlist(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext == "plist" || ext == "strings"
    }
}
