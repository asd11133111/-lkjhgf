//
//  AboutView.swift
//  UnlockedIPCC
//
//  关于页面：仅显示「自研软件」。
//

import SwiftUI

struct AboutView: View {
    var body: some View {
        Text("自研软件")
            .font(.title2.bold())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("关于")
            .navigationBarTitleDisplayMode(.inline)
    }
}
