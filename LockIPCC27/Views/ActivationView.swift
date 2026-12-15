//
//  ActivationView.swift
//  UnlockedIPCC
//
//  激活界面：离线一机一码。
//  1) 展示本机机器码，发给开发者；
//  2) 开发者用出码工具按机器码+密钥算出激活码；
//  3) 用户输入激活码，本 App 用同一算法校验，通过后展示设备信息。
//  结果本地持久化，重启后仍为已激活。
//

import SwiftUI

struct ActivationView: View {
    @AppStorage("lockipcc.activated") private var activated: Bool = false
    @State private var code: String = ""
    @State private var showError: Bool = false

    private let machine = ActivationKit.machineCode()

    var body: some View {
        List {
            Section {
                HStack {
                    Text(machine)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button("复制") { UIPasteboard.general.string = machine }
                }
            } header: {
                Text("本机机器码（发给开发者获取激活码）")
            } footer: {
                Text("一机一码 · 激活码与本机绑定，换机无效。")
            }

            if !activated {
                Section {
                    TextField("XXXX-XXXX-XXXX-XXXX", text: $code)
                        .autocapitalization(.allCharacters)
                        .disableAutocorrection(true)
                        .textContentType(.oneTimeCode)
                    Button("激活") { performActivate() }
                        .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
                    if showError {
                        Text("激活码无效，请确认与本机机器码匹配。")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("输入激活码")
                }
            }

            if activated {
                Section {
                    InfoRow(title: "机型", value: ActivationKit.modelName())
                    InfoRow(title: "系统版本", value: ActivationKit.osVersion())
                    InfoRow(title: "序列号", value: ActivationKit.serialDisplay())
                    InfoRow(title: "激活状态", value: "已激活（绑定本机）")
                } header: {
                    Text("激活成功 · 设备信息")
                }
                Section {
                    Button("退出登录 / 清除激活") {
                        activated = false
                        code = ""
                    }
                    .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("软件激活")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func performActivate() {
        if ActivationKit.verify(code) {
            activated = true
            showError = false
            ActivationKit.reportActivation()
        } else {
            showError = true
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
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.footnote)
    }
}
