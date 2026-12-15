//
//  PlistDocument.swift
//  UnlockedIPCC
//
//  Plist 文档模型，对应原 App 中的 PlistDocument / PlistModel。
//  支持 XML 与二进制 plist 的读取、编辑与写回。
//

import Foundation

/// Plist 中的可编辑节点。用枚举统一表示 Foundation 支持的 plist 类型。
indirect enum PlistValue: Identifiable {
    case string(String)
    case number(NSNumber)
    case date(Date)
    case data(Data)
    case bool(Bool)
    case array([PlistValue])
    case dictionary([(key: String, value: PlistValue)])

    var id: UUID { UUID() }

    /// 类型标签，供界面显示
    var typeLabel: String {
        switch self {
        case .string:    return "String"
        case .number:    return "Number"
        case .date:      return "Date"
        case .data:      return "Data"
        case .bool:      return "Boolean"
        case .array:     return "Array"
        case .dictionary:return "Dictionary"
        }
    }

    /// 是否容器（可展开）
    var isContainer: Bool {
        switch self {
        case .array, .dictionary: return true
        default: return false
        }
    }

    var childCount: Int {
        switch self {
        case .array(let a):        return a.count
        case .dictionary(let d):   return d.count
        default: return 0
        }
    }
}

/// 一一对应关系：把 Any(plist) 转成 PlistValue
func convertToPlistValue(_ any: Any) -> PlistValue {
    if let dict = any as? [String: Any] {
        let pairs = dict.map { (key: $0.key, value: convertToPlistValue($0.value)) }
            .sorted { $0.key < $1.key }
        return .dictionary(pairs)
    }
    if let array = any as? [Any] {
        return .array(array.map { convertToPlistValue($0) })
    }
    if let bool = any as? Bool {
        return .bool(bool)
    }
    if let str = any as? String {
        return .string(str)
    }
    if let date = any as? Date {
        return .date(date)
    }
    if let data = any as? Data {
        return .data(data)
    }
    if let num = any as? NSNumber {
        return .number(num)
    }
    return .string("\(any)")
}

/// 反向转换：PlistValue -> Any（用于 PropertyListSerialization 写回）
func convertToAny(_ value: PlistValue) -> Any {
    switch value {
    case .string(let s):    return s
    case .number(let n):    return n
    case .date(let d):      return d
    case .data(let d):      return d
    case .bool(let b):      return b
    case .array(let a):     return a.map { convertToAny($0) }
    case .dictionary(let d):
        var result: [String: Any] = [:]
        for pair in d { result[pair.key] = convertToAny(pair.value) }
        return result
    }
}

/// Plist 文档：持有根节点的 ObservableObject
final class PlistDocument: ObservableObject {
    @Published var root: PlistValue = .dictionary([])
    @Published var filePath: String = ""
    @Published var isBinary: Bool = false
    @Published var errorMessage: String?

    /// 从路径加载 plist
    func load(path: String) {
        self.filePath = path
        guard let data = FileManager.default.contents(atPath: path) else {
            errorMessage = "无法读取文件：\(path)"
            return
        }
        load(data: data)
    }

    /// 从 Data 加载 plist
    func load(data: Data) {
        var format = PropertyListSerialization.PropertyListFormat.xml
        do {
            let obj = try PropertyListSerialization.propertyList(
                from: data,
                options: [.mutableContainersAndLeaves],
                format: &format
            )
            isBinary = (format == .binary)
            root = convertToPlistValue(obj)
            errorMessage = nil
        } catch {
            errorMessage = "解析 plist 失败：\(error.localizedDescription)"
        }
    }

    /// 写回文件（保持原格式 XML / 二进制）
    func save() throws {
        let obj = convertToAny(root)
        let format: PropertyListSerialization.PropertyListFormat = isBinary ? .binary : .xml
        let data = try PropertyListSerialization.data(fromPropertyList: obj, format: format, options: 0)
        try data.write(to: URL(fileURLWithPath: filePath))
    }

    /// 以指定格式导出为 Data
    func exportData(binary: Bool) throws -> Data {
        let obj = convertToAny(root)
        return try PropertyListSerialization.data(
            fromPropertyList: obj,
            format: binary ? .binary : .xml,
            options: 0
        )
    }
}
