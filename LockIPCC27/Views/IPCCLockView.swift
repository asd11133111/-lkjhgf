//
//  IPCCLockView.swift
//  UnlockedIPCC
//
//  主界面（默认页）：IPCC 锁定面板。选卡位、填 MNC 与配置路径，
//  一键写入 IMS 注册代码并锁定配置文件与 Carrier Bundles 四个目录。
//  右上角钥匙入口进入软件激活。
//

import SwiftUI

struct IPCCLockView: View {
    @State private var slot: Int = 1
    @State private var mnc: String = "001"
    @State private var plistPath: String = ""
    @State private var busy = false
    @State private var result: String?
    @State private var locked = false
    @State private var fileLocked = false
    @State private var dirLockedCount = 0
    @State private var showConfirm = false
    @State private var showRestoreConfirm = false
    @State private var showDirLockConfirm = false
    @State private var showDirUnlockConfirm = false
    @State private var showLockAllConfirm = false
    @State private var showActivation = false
    @State private var profiles: [CarrierProfile] = []
    @State private var detectError: String?
    @State private var detecting = false
    @State private var showDetectSheet = false
    @State private var diagText: String = ""
    @AppStorage("lockipcc.activated") private var activated: Bool = false

    private let service = IPCCLockService.shared
    private let detector = IPCCDetector.shared

    // MARK: - Body（拆分成多个子视图，避免 SwiftUI 类型检查超时）

    var body: some View {
        configuredContent
            .alert("确认锁定 IPCC？", isPresented: $showConfirm) {
                Button("取消", role: .cancel) {}
                Button("锁定", role: .destructive) { performLock() }
            } message: {
                Text("将修改卡\(slot)的 carrier 配置，并锁定配置文件及 Carrier Bundles 下的 BundleLinks / ICCIDCache / Library / Overlay 四个目录。请确认路径与 MNC 无误。")
            }
            .alert("确认锁定全部卡槽？", isPresented: $showLockAllConfirm) {
                Button("取消", role: .cancel) {}
                Button("锁定全部", role: .destructive) { performLockAll() }
            } message: {
                Text("将把检测到的每个 carrier 配置按各自运营商(MNC)分别写入 IMS 注册代码并锁定配置文件，然后锁定 Carrier Bundles 四个共享目录。请确认检测结果无误。")
            }
            .alert("确认还原 IPCC？", isPresented: $showRestoreConfirm) {
                Button("取消", role: .cancel) {}
                Button("还原", role: .destructive) { performRestore() }
            } message: {
                Text("将解除配置文件与 Carrier Bundles 四个目录的锁定，并把配置恢复到锁定前的状态。请确认路径无误。")
            }
            .alert("确认锁定四个目录？", isPresented: $showDirLockConfirm) {
                Button("取消", role: .cancel) {}
                Button("锁定", role: .destructive) { performDirectoryLock(locked: true) }
            } message: {
                Text("将给 BundleLinks、ICCIDCache、Library、Overlay 四个目录加 UF_IMMUTABLE 不可变标志，防止 OTA 覆盖。不会修改 IMS 注册代码。")
            }
            .alert("确认解锁四个目录？", isPresented: $showDirUnlockConfirm) {
                Button("取消", role: .cancel) {}
                Button("解锁", role: .destructive) { performDirectoryLock(locked: false) }
            } message: {
                Text("将解除 BundleLinks、ICCIDCache、Library、Overlay 四个目录的 UF_IMMUTABLE 不可变标志。不会修改 IMS 注册代码。")
            }
    }

    private var configuredContent: some View {
        listContent
            .navigationTitle("IPCC 锁定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showActivation = true } label: {
                        Image(systemName: "key.fill")
                    }
                }
            }
            .sheet(isPresented: $showActivation) {
                NavigationStack { ActivationView() }
            }
            .sheet(isPresented: $showDetectSheet) {
                DetectResultSheet(
                    isPresented: $showDetectSheet,
                    profiles: profiles,
                    diagText: diagText,
                    onSelect: { apply(profile: $0) }
                )
            }
            .onAppear {
                refreshLockStatus()
                // 已激活设备（含升级安装的老用户）每次进入主页补报一次，
                // 后台按机器码去重，只累计使用次数；未激活不上报。
                if activated { ActivationKit.reportActivation() }
            }
    }

    private var listContent: some View {
        List {
            heroSection
            statusSection
            activationSection
            detectSection
            detectErrorSection
            settingsSection
            lockButtonSection
            lockAllButtonSection
            restoreButtonSection
            directorySection
            resultSection
        }
    }

    // MARK: - 列表分区

    private var heroSection: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(Color.white.opacity(0.18))
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                Text("锁定 IPCC")
                    .font(.title2).fontWeight(.semibold)
                Text("支持 iOS 18.0 – 27.3 beta")
                    .font(.caption).opacity(0.9)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .background(heroGradient)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
        }
    }

    private var heroGradient: LinearGradient {
        LinearGradient(
            colors: [.blue, Color(.sRGB, red: 0, green: 0.38, blue: 0.8)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var statusSection: some View {
        Section {
            HStack(spacing: 12) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 12, height: 12)
                VStack(alignment: .leading, spacing: 3) {
                    Text(statusTitle).fontWeight(.semibold)
                    Text(statusDetail)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(statusBadge)
                    .font(.caption2)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(statusColor.opacity(0.14))
                    .clipShape(Capsule())
            }
            .padding(.vertical, 4)
        }
    }

    private var hasAnyLock: Bool {
        fileLocked || dirLockedCount > 0
    }

    private var statusTitle: String {
        if locked { return "已锁定" }
        if hasAnyLock { return "部分锁定" }
        return "未锁定"
    }

    private var statusBadge: String {
        if locked { return "已锁定" }
        if hasAnyLock { return "部分锁定" }
        return "待锁定"
    }

    private var statusColor: Color {
        locked ? .green : (hasAnyLock ? .orange : .gray)
    }

    private var statusDetail: String {
        if hasAnyLock {
            let file = fileLocked ? "配置文件已锁" : "配置文件未锁"
            return "\(file) · Carrier Bundles 四目录：\(dirLockedCount)/\(service.carrierDirectoryPaths.count) 已锁定"
        }
        return "尚未写入 IMS 注册代码 / 尚未锁定目录"
    }

    @ViewBuilder
    private var activationSection: some View {
        if !activated {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "key.fill")
                        .foregroundStyle(.orange)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("尚未激活").fontWeight(.semibold)
                        Text("请先激活本设备，才能锁定 / 还原 IPCC。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("去激活") { showActivation = true }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var detectSection: some View {
        Section {
            Button {
                detect()
            } label: {
                HStack {
                    Spacer()
                    if detecting { ProgressView() }
                    Image(systemName: "waveform.path.ecg")
                    Text(detecting ? "正在扫描设备…" : "自动检测当前设备配置")
                        .fontWeight(.semibold)
                    Spacer()
                }
            }
            .disabled(detecting)
        } footer: {
            Text("扫描 Overlay 目录，从配置文件名读出运营商 / 机型 / 版本，自动填好 MNC 与路径（需提权成功）。")
        }
    }

    @ViewBuilder
    private var detectErrorSection: some View {
        if let detectError {
            Section {
                Text(detectError).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var settingsSection: some View {
        Section("锁定设置") {
            Picker("选择 SIM 卡", selection: $slot) {
                Text("卡 1").tag(1)
                Text("卡 2").tag(2)
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 6) {
                Text("运营商 MNC")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("例如 001", text: $mnc)
                    .keyboardType(.numberPad)
                Text("按自己 SIM 卡填写：联通 46001 填 001，移动 46000 填 000，电信 46011 填 011。填错会导致无高清通话。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 6) {
                Text("配置文件路径")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("…/Overlay/device+carrier+46001+D74+64.0.plist", text: $plistPath)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .font(.system(.footnote, design: .monospaced))
                Text("目录固定，文件名随运营商(MNC)、机型板号、运营商版本变化。请填设备上看到的完整文件名，勿照抄示例。")
                    .font(.caption2).foregroundStyle(.orange)
            }
            .padding(.vertical, 4)
        }
    }

    private var lockButtonSection: some View {
        Section {
            Button {
                showConfirm = true
            } label: {
                HStack {
                    Spacer()
                    if busy { ProgressView() }
                    Text(busy ? "正在锁定…" : "一键锁定 IPCC")
                        .fontWeight(.semibold)
                    Spacer()
                }
            }
            .disabled(busy || !activated || mnc.isEmpty || plistPath.isEmpty)
        } footer: {
            Text(activated ? "写入 IMS 注册代码，并锁定配置文件与 Carrier Bundles 四个目录 · 完成后重启设备生效" : "请先激活软件后再执行锁定。")
        }
    }

    private var lockAllButtonSection: some View {
        Section {
            Button {
                showLockAllConfirm = true
            } label: {
                HStack {
                    Spacer()
                    if busy { ProgressView() }
                    Image(systemName: "lock.circle.fill")
                    Text(busy ? "正在锁定全部…" : "一键锁定全部卡槽")
                        .fontWeight(.semibold)
                    Spacer()
                }
            }
            .disabled(busy || !activated)
        } footer: {
            Text(activated ? "自动扫描所有配置，卡1卡2各按自己的运营商代码写入并锁定。适合双卡都要开高清通话。" : "请先激活软件后再执行锁定。")
        }
    }

    private var restoreButtonSection: some View {
        Section {
            Button {
                showRestoreConfirm = true
            } label: {
                HStack {
                    Spacer()
                    if busy { ProgressView() }
                    Image(systemName: "arrow.uturn.backward.circle")
                    Text(busy ? "正在还原…" : "一键还原 IPCC")
                        .fontWeight(.semibold)
                    Spacer()
                }
                .foregroundStyle(.orange)
            }
            .disabled(busy || !activated || plistPath.isEmpty)
        } footer: {
            Text(activated ? "解除配置文件与 Carrier Bundles 四个目录的锁定，并恢复锁定前的原始配置 · 完成后重启设备生效" : "请先激活软件后再执行还原。")
        }
    }

    private var directorySection: some View {
        Section {
            Button {
                showDirLockConfirm = true
            } label: {
                HStack {
                    Spacer()
                    Image(systemName: "folder.fill.badge.person.crop")
                    Text("仅锁定四个目录")
                        .fontWeight(.semibold)
                    Spacer()
                }
            }
            .disabled(busy || !activated)

            Button {
                showDirUnlockConfirm = true
            } label: {
                HStack {
                    Spacer()
                    Image(systemName: "folder.fill.badge.plus")
                    Text("仅解锁四个目录")
                        .fontWeight(.semibold)
                    Spacer()
                }
                .foregroundStyle(.orange)
            }
            .disabled(busy || !activated)
        } header: {
            Text("Carrier Bundles 四目录锁")
        } footer: {
            Text("四个目录：BundleLinks、ICCIDCache、Library、Overlay。单独锁定 / 解锁不会改写 IMS 注册代码。")
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        if let result {
            Section("执行结果") {
                Text(result)
                    .font(.footnote)
                    .textSelection(.enabled)
            }
        }
    }

    // MARK: - 检测逻辑

    private func detect() {
        detecting = true
        detectError = nil
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let found = try detector.detect()
                let diag = detector.diagnostics()
                DispatchQueue.main.async {
                    self.detecting = false
                    self.profiles = found
                    self.diagText = diag
                    if found.count == 1 {
                        apply(profile: found[0])
                    } else if found.isEmpty {
                        self.detectError = "未找到配置文件，请手动填写路径。"
                    } else {
                        self.showDetectSheet = true
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.detecting = false
                    self.detectError = error.localizedDescription
                }
            }
        }
    }

    private func apply(profile: CarrierProfile) {
        if !profile.mnc.isEmpty { mnc = profile.mnc }
        plistPath = profile.path
        if let s = profile.inUseSlot { slot = s }
        showDetectSheet = false
        detectError = nil
        refreshLockStatus()
    }

    /// 从文件系统回读真实锁定状态，避免“锁上了但界面仍显示待锁定”
    private func refreshLockStatus() {
        DispatchQueue.global(qos: .utility).async {
            let status = service.currentLockStatus(plistPath: plistPath.isEmpty ? nil : plistPath)
            DispatchQueue.main.async {
                self.fileLocked = status.fileLocked
                self.dirLockedCount = status.dirLockedCount
                self.locked = status.fileLocked || status.dirLockedCount == status.dirTotal
            }
        }
    }

    // MARK: - 执行操作

    private func performLock() {
        guard activated else {
            result = "✗ 请先激活软件后再锁定。"
            return
        }
        busy = true
        result = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let r: String
            var ok = false
            do {
                let res = try service.lock(plistPath: plistPath, mnc: mnc)
                ok = true
                let dirLines = res.directoryStatuses.map { statusLine($0, locked: true) }
                    .joined(separator: "\n")
                let okCount = res.directoryStatuses.filter { $0.ok }.count
                var text = "卡位：卡\(slot)"
                text += "\n文件：\(res.plistPath)"
                text += "\n配置文件锁：\(res.fileLocked ? "已生效" : "未生效")"
                text += "\nCarrier Bundles 四目录：\(okCount)/\(res.directoryStatuses.count) 已锁定"
                text += "\n\(dirLines)"
                text += "\n\n写入内容：\n" + res.writtenKeys.joined(separator: "\n")
                text += "\n\n请重启设备生效。"
                if let warning = res.warning { text += "\n\n⚠️ \(warning)" }
                r = text
            } catch {
                r = "✗ 失败：\(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                self.busy = false
                self.result = r
                if ok { self.locked = true }
                self.refreshLockStatus()
            }
        }
    }

    /// 一键锁定全部卡槽：若尚未检测则先现场扫描，再对每个配置按自身 MNC 锁定。
    private func performLockAll() {
        guard activated else {
            result = "✗ 请先激活软件后再锁定。"
            return
        }
        busy = true
        result = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let r: String
            var ok = false
            do {
                // 优先用之前检测到的列表；没有则现场再扫一次
                let list: [CarrierProfile]
                if profiles.isEmpty {
                    list = try detector.detect()
                } else {
                    list = profiles
                }
                guard !list.isEmpty else {
                    throw IPCCDetectError.noCarrierFile(detector.overlayDir)
                }

                let res = service.lockAll(profiles: list)
                ok = res.successCount > 0

                var text = "一键锁定全部：\(res.successCount)/\(res.totalCount) 个配置成功\n"
                for f in res.files {
                    if f.skipped {
                        text += "\n  – \(f.name)：\(f.detail)"
                    } else {
                        text += "\n  \(f.ok ? "✓" : "✗") \(f.name)｜MNC \(f.mnc)：\(f.detail)"
                    }
                }
                let dirOK = res.directoryStatuses.filter { $0.ok }.count
                text += "\n\nCarrier Bundles 四目录：\(dirOK)/\(res.directoryStatuses.count) 已锁定"
                for s in res.directoryStatuses where !s.ok {
                    text += "\n  ✗ \(s.name)：\(s.detail)"
                }
                text += "\n\n每个配置使用其文件名对应的运营商代码，卡1卡2互不串台。请重启设备生效。"
                r = text
            } catch {
                r = "✗ 失败：\(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                self.busy = false
                self.result = r
                if ok { self.locked = true }
                self.refreshLockStatus()
            }
        }
    }

    private func performDirectoryLock(locked: Bool) {
        guard activated else {
            result = "✗ 请先激活软件后再操作目录锁。"
            return
        }
        busy = true
        result = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let statuses = locked ? service.lockCarrierDirectories() : service.unlockCarrierDirectories()
            let okCount = statuses.filter { $0.ok }.count
            let title = locked ? "四目录锁定完成" : "四目录解锁完成"
            let lines = statuses.map { s in
                "  \(s.ok ? "✓" : "✗") \(s.name)：\(s.ok ? (locked ? "已锁定" : "已解锁") : s.detail)\n    \(s.path)"
            }.joined(separator: "\n")
            let r = "\(title)：\(okCount)/\(statuses.count) 成功\n\(lines)"
            DispatchQueue.main.async {
                self.busy = false
                self.result = r
                self.refreshLockStatus()
            }
        }
    }

    private func performRestore() {
        guard activated else {
            result = "✗ 请先激活软件后再还原。"
            return
        }
        busy = true
        result = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let r: String
            var ok = false
            do {
                let res = try service.restore(plistPath: plistPath)
                ok = true
                let source = res.restoredFromBackup ? "已从备份恢复到锁定前的原始状态" : "未找到备份，已移除 IMS 注册键（尽力还原）"
                let dirLines = res.directoryStatuses.map { statusLine($0, locked: false) }
                    .joined(separator: "\n")
                let okCount = res.directoryStatuses.filter { $0.ok }.count
                var text = "✓ 还原成功"
                text += "\n文件：\(res.plistPath)"
                text += "\n配置文件已解锁：\(res.unlocked)"
                text += "\nCarrier Bundles 四目录：\(okCount)/\(res.directoryStatuses.count) 已解锁"
                text += "\n\(dirLines)"
                text += "\n方式：\(source)"
                text += "\n\n请重启设备生效。"
                r = text
            } catch {
                r = "✗ 还原失败：\(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                self.busy = false
                self.result = r
                if ok { self.locked = false }
                self.refreshLockStatus()
            }
        }
    }

    private func statusLine(_ s: CarrierDirLockStatus, locked: Bool) -> String {
        if s.ok {
            return "  ✓ \(s.name)：\(locked ? "已锁定" : "已解锁")"
        }
        return "  ✗ \(s.name)：\(s.detail)"
    }
}

// MARK: - 检测结果弹窗（独立视图，降低主 body 的复杂度）

private struct DetectResultSheet: View {
    @Binding var isPresented: Bool
    let profiles: [CarrierProfile]
    let diagText: String
    let onSelect: (CarrierProfile) -> Void

    private var newestVersion: Int {
        profiles.first?.versionNumber ?? 0
    }

    var body: some View {
        List {
            Section {
                Text("带「卡1在用 / 卡2在用」标记的是当前 SIM 卡槽实际使用的配置，优先选它。其余按版本从新到旧排序。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("候选配置") {
                ForEach(profiles) { p in
                    Button {
                        onSelect(p)
                    } label: {
                        profileRow(p)
                    }
                }
            }

            Section("诊断信息（用于排查卡槽识别）") {
                if diagText.isEmpty {
                    Text("尚未生成").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(diagText)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("检测结果")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { isPresented = false }
            }
        }
    }

    @ViewBuilder
    private func profileRow(_ p: CarrierProfile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(p.displayName).fontWeight(.semibold)
                if let s = p.inUseSlot {
                    Text("卡\(s)在用")
                        .font(.caption2).fontWeight(.semibold)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .foregroundStyle(.white)
                        .background(Color.blue)
                        .clipShape(Capsule())
                }
                if p.versionNumber == newestVersion {
                    Text("最新")
                        .font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.green.opacity(0.15))
                        .clipShape(Capsule())
                }
                Spacer()
            }
            Text(p.name)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}
