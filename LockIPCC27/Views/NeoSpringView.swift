//
//  NeoSpringView.swift
//  UnlockedIPCC
//
//  WKWebView 的 UIViewRepresentable 封装，以及 respring 设置页。
//  对应原 App 中的 NeoSpringView / neospringHTML。
//

import SwiftUI
import WebKit

/// 承载 NeoSpring 载荷的无界面 WebView
final class NeospringWebView: WKWebView {
    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        configuration.websiteDataStore = .default()
        super.init(frame: frame, configuration: configuration)
        isUserInteractionEnabled = false
        alpha = 0.01
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }
}

/// Respring 设置页
struct NeoSpringView: View {
    @State private var showingConfirm = false

    var body: some View {
        List {
            Section {
                Button {
                    showingConfirm = true
                } label: {
                    Label("触发 Respring（NeoSpring）", systemImage: "arrow.triangle.2.circlepath")
                }
                .foregroundStyle(.orange)
            } footer: {
                Text("通过在 WebKit 中制造内存压力使 SpringBoard 重启。适用于未越狱环境；重启期间请勿操作设备。")
            }

            Section("其他") {
                Button {
                    RespringHelper.openWallpaperSettings()
                } label: {
                    Label("打开壁纸设置", systemImage: "photo")
                }
            }
        }
        .navigationTitle("Respring")
        .navigationBarTitleDisplayMode(.inline)
        .alert("确认重启桌面？", isPresented: $showingConfirm) {
            Button("取消", role: .cancel) {}
            Button("重启", role: .destructive) {
                RespringHelper.triggerNeoSpring()
            }
        } message: {
            Text("设备桌面将重新启动，未保存的内容可能丢失。")
        }
    }
}
