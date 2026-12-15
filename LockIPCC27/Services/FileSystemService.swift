//
//  FileSystemService.swift
//  LockIPCC27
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
            newFlags |= UInt32(FileFlags.userImmutable | FileFlags.systemImmutable)
        } else {
            newFlags &= ~UInt32(FileFlags.userImmutable | FileFlags.systemImmutable)
        }
        // Darwin 的 chflags 第二个参数是 Int32，而 st_flags 为 UInt32，需按位转换
        guard chflags(path, Int32(bitPattern: newFlags)) == 0 else {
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
