//
//  ContentView.swift
//  UnlockedIPCC
//
//  主界面：打开即锁 IPCC 面板，另有关于页。激活入口在锁 IPCC 页右上角。
//

import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            NavigationStack {
                IPCCLockView()
            }
            .tabItem {
                Label("锁 IPCC", systemImage: "lock.shield.fill")
            }

            NavigationStack {
                ConfigInspectView()
            }
            .tabItem {
                Label("查看配置", systemImage: "doc.text.magnifyingglass")
            }

            NavigationStack {
                AboutView()
            }
            .tabItem {
                Label("关于", systemImage: "info.circle.fill")
            }
        }
        .tint(.blue)
    }
}
