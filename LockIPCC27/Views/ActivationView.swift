//
//  ActivationView.swift
//  LockIPCC27
//
//  激活界面：一机一码。
//  1) 展示本机机器码，用户发给开发者；
//  2) 开发者在后台按机器码出激活码；
//  3) 用户输入激活码，激活后展示机型 / 系统版本 / 序列号。
//  当前为界面演示：机器码与设备信息用示例数据，校验需接入服务端。
//

import SwiftUI

struct ActivationView: View {
    @State private var code: String = ""
    @State private var activated: Bool = false

    // 示例数据（真实场景由服务端按机器码返回）
    private let machineCode = "MC-F2LX9K-7Q6V-2753"
    private let modelName = "iPhone 16 Pro Max"
    private let osVersion = "iOS 27.3 beta (25D5217d)"
    private let serialNumber = "F2LX9K7Q6V8D"

    var body: some View {
        List {
            Section {
                HStack {
                    Text(machineCode)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button("复制") { UIPasteboard.general.string = machineCode }
                }
            } header: {
                Text("本机机器码（发给开发者获取激活码）")
            } footer: {
                Text("一机一码 · 激活码与本机绑定，换机无效。")
            }

            Section {
                TextField("例如 ABCD-EFGH-IJKL", text: $code)
                    .autocapitalization(.allCharacters)
                    .disableAutocorrection(true)
                Button("激活") {
                    if !code.trimmingCharacters(in: .whitespaces).isEmpty {
                        activated = true
                    }
                }
            } header: {
                Text("输入激活码")
            }

            if activated {
                Section {
                    InfoRow(title: "机型", value: modelName)
                    InfoRow(title: "系统版本", value: osVersion)
                    InfoRow(title: "序列号", value: serialNumber)
                    InfoRow(title: "激活状态", value: "已激活（绑定本机）")
                } header: {
                    Text("激活成功 · 设备信息")
                } footer: {
                    Text("演示数据，真实激活需接入服务端校验。")
                }
            }
        }
        .navigationTitle("软件激活")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct InfoRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.footnote)
    }
}
