//
//  PlistEditor.swift
//  UnlockedIPCC
//
//  Plist 编辑器，对应原 App 的 PlistEditor / PlistDocument。
//  递归展示 plist 树，可编辑字符串/数字/布尔，并可保存回文件。
//

import SwiftUI

struct PlistEditorView: View {
    let path: String

    @Environment(\.dismiss) private var dismiss
    @StateObject private var document = PlistDocument()
    @State private var showExport = false
    @State private var toast: String?

    private let fs = FileSystemService.shared

    var body: some View {
        NavigationStack {
            Group {
                if let error = document.errorMessage {
                    ContentUnavailableView {
                        Label("无法打开", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    }
                } else {
                    List {
                        PlistNodeView(node: document.root)
                    }
                }
            }
            .navigationTitle((path as NSString).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack {
                        Button {
                            export()
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Button("保存") { save() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.footnote)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.75), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(.bottom, 20)
                        .transition(.opacity)
                }
            }
            .task {
                // PlistDocument 内部用 FileManager 直接读写，先确保该路径已授权
                _ = AccessManager.shared.provider.ensureAccess(for: path)
                document.load(path: path)
            }
            .sheet(isPresented: $showExport) {
                if let url = exportFileURL() {
                    ShareLink(item: url, subject: Text((path as NSString).lastPathComponent)) {
                        Label("分享文件", systemImage: "square.and.arrow.up")
                    }
                    .padding()
                }
            }
        }
    }

    private func save() {
        do {
            try document.save()
            showToast("保存成功")
        } catch {
            showToast("保存失败：\(error.localizedDescription)")
        }
    }

    private func export() {
        showExport = true
    }

    private func exportFileURL() -> URL? {
        guard let data = try? document.exportData(binary: document.isBinary) else { return nil }
        let name = (path as NSString).lastPathComponent
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-" + UUID().uuidString + "-" + name)
        try? data.write(to: url)
        return url
    }

    private func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation { toast = nil }
        }
    }
}

// MARK: - 递归节点视图

struct PlistNodeView: View {
    let node: PlistValue
    @State private var expanded: Bool = true

    @ViewBuilder
    var body: some View {
        Group {
            switch node {
            case .dictionary(let pairs):
                DisclosureGroup(isExpanded: $expanded) {
                    ForEach(pairs, id: \.key) { pair in
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(pair.key)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            PlistValueView(value: pair.value)
                        }
                        // 字典中的容器值另起一行递归展示
                        if pair.value.isContainer {
                            PlistNodeView(node: pair.value)
                                .padding(.leading, 12)
                        }
                    }
                } label: {
                    Label("Dictionary (\(pairs.count))", systemImage: "curlybraces")
                }

            case .array(let values):
                DisclosureGroup(isExpanded: $expanded) {
                    ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                        HStack(alignment: .firstTextBaseline) {
                            Text("[\(index)]")
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            PlistValueView(value: value)
                        }
                        if value.isContainer {
                            PlistNodeView(node: value)
                                .padding(.leading, 12)
                        }
                    }
                } label: {
                    Label("Array (\(values.count))", systemImage: "square.and.line.vertical.and.square")
                }

            default:
                HStack {
                    Text(node.typeLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    PlistValueView(value: node)
                }
            }
        }
    }
}

/// 叶子值展示
struct PlistValueView: View {
    let value: PlistValue
    @ViewBuilder
    var body: some View {
        Group {
            switch value {
            case .string(let s):   Text(s)
            case .number(let n):   Text(n.stringValue)
            case .bool(let b):     Text(b ? "true" : "false").foregroundStyle(b ? .green : .red)
            case .date(let d):     Text(d.formatted())
            case .data(let d):     Text("<\(d.count) bytes>")
            case .array:           EmptyView()
            case .dictionary:      EmptyView()
            }
        }
        .font(.footnote)
        .lineLimit(1)
        .truncationMode(.middle)
    }
}
