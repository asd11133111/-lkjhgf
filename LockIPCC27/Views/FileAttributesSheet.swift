//
//  FileAttributesSheet.swift
//  UnlockedIPCC
//
//  文件属性面板，对应原 App 的 FileAttributesSheet。
//  显示路径、类型、权限（八进制，可编辑）、BSD flags，并提供锁定/解锁开关。
//

import SwiftUI

struct FileAttributesSheet: View {
    let item: FSItem
    var onChanged: () -> Void

    @State private var octal: String
    @State private var locked: Bool
    @State private var message: String?

    private let fs = FileSystemService.shared

    init(item: FSItem, onChanged: @escaping () -> Void) {
        self.item = item
        self.onChanged = onChanged
        _octal = State(initialValue: item.octalMode)
        _locked = State(initialValue: item.isLocked)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("文件信息") {
                    InfoRow(title: "名称", value: item.name)
                    InfoRow(title: "完整路径", value: item.path)
                    InfoRow(title: "类型", value: item.isSymlink ? "符号链接" : (item.isDirectory ? "目录" : "文件"))
                    InfoRow(title: "大小", value: item.displaySize)
                    InfoRow(title: "权限", value: item.symbolicMode)
                    if let date = item.modificationDate {
                        InfoRow(title: "修改时间", value: date.formatted())
                    }
                }

                Section("权限 (chmod)") {
                    HStack {
                        TextField("例如 0644", text: $octal)
                            .textFieldStyle(.roundedBorder)
                            .autocapitalization(.none)
                        Button("应用") { applyMode() }
                            .buttonStyle(.bordered)
                    }
                    Text("输入八进制权限位，例如 0755。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("不可变标志 (chflags)") {
                    Toggle(isOn: $locked) {
                        Label("锁定文件（防止修改/删除）", systemImage: "lock.fill")
                    }
                    .onChange(of: locked) { _, newValue in
                        applyLock(newValue)
                    }
                    Text("对应 UF_IMMUTABLE / SF_IMMUTABLE 标志。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let message {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(message.contains("成功") ? .green : .red)
                    }
                }
            }
            .navigationTitle("属性")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { onChanged() }
                }
            }
        }
    }

    private func applyMode() {
        do {
            try fs.setMode(octal: octal, at: item.path)
            message = "权限已修改为 \(octal)（成功）"
            onChanged()
        } catch {
            message = error.localizedDescription
        }
    }

    private func applyLock(_ value: Bool) {
        do {
            try fs.setLocked(value, at: item.path)
            message = value ? "文件已锁定（成功）" : "文件已解锁（成功）"
            onChanged()
        } catch {
            message = error.localizedDescription
        }
    }
}

private struct InfoRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.footnote)
    }
}
