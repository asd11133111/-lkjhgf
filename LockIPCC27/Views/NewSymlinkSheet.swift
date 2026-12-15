//
//  NewSymlinkSheet.swift
//  UnlockedIPCC
//
//  新建符号链接面板，对应原 App 的 NewSymlinkSheet。
//

import SwiftUI

struct NewSymlinkSheet: View {
    let currentPath: String
    var onCreated: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var targetPath: String = ""
    @State private var linkName: String = ""
    @State private var message: String?

    private let fs = FileSystemService.shared

    var body: some View {
        NavigationStack {
            Form {
                Section("链接指向（目标）") {
                    TextField("/path/to/target", text: $targetPath)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                Section("链接名称") {
                    TextField("例如 carrier.bundle", text: $linkName)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Text("将创建于：\(fullLinkPath)")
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
            .navigationTitle("新建符号链接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") { create() }
                }
            }
        }
    }

    private var fullLinkPath: String {
        (currentPath as NSString).appendingPathComponent(linkName)
    }

    private func create() {
        guard !targetPath.isEmpty, !linkName.isEmpty else {
            message = "请填写目标路径与链接名称"
            return
        }
        do {
            try fs.createSymlink(target: targetPath, at: fullLinkPath)
            onCreated()
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}
