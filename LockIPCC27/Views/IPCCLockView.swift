//
//  IPCCLockView.swift
//  UnlockedIPCC
//
//  主界面（默认页）：IPCC 锁定面板。
//  卡1 / 卡2 各有独立的 MNC 与配置路径，互不覆盖，可分别锁定 / 还原。
//  另保留「一键锁定全部卡槽」与四目录单独锁。右上角钥匙入口进入软件激活。
//

import SwiftUI

/// 单个卡槽的可编辑配置，两卡各自独立保存
/// - mccmnc：v20 模式用的 5 位 PLMN（如 46011），是本版一键锁的主入参
/// - mnc / plistPath：旧版手动模式保留字段（兼容历史配置）
private struct SlotConfig {
    var mccmnc: String = ""
    var mnc: String = ""
    var plistPath: String = ""
}

struct IPCCLockView: View {
    @State private var slot1 = SlotConfig()
    @State private var slot2 = SlotConfig()
    @State private var busy = false
    @State private var result: String?
    @State private var slot1FileLocked = false
    @State private var slot2FileLocked = false
    @State private var dirLockedCount = 0
    @State private var showLockConfirm = false
    @State private var showRestoreConfirm = false
    @State private var pendingSlot = 1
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
            .alert("确认锁定卡\(pendingSlot)？", isPresented: $showLockConfirm) {
                Button("取消", role: .cancel) {}
                Button("锁定", role: .destructive) { performLock() }
            } message: {
                Text("将按官方 v2.0 方式：把内置完整 carrier 配置整份替换到卡\(pendingSlot)，写入 IMS 注册代码（含 VoLTE 基础设施），重指向 carrier bundle 链接并设 0755 权限。请确认该卡 5 位 MCC+MNC 无误。")
            }
            .alert("确认还原卡\(pendingSlot)？", isPresented: $showRestoreConfirm) {
                Button("取消", role: .cancel) {}
                Button("还原", role: .destructive) { performRestore() }
            } message: {
                Text("将解除卡\(pendingSlot)配置文件与 Carrier Bundles 四个目录的锁定，并把该卡配置恢复到锁定前状态。")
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
            .alert("确认锁定全部卡槽？", isPresented: $showLockAllConfirm) {
                Button("取消", role: .cancel) {}
                Button("锁定全部", role: .destructive) { performLockAll() }
            } message: {
                Text("将把检测到的每个 carrier 配置按各自运营商(MNC)分别写入 IMS 注册代码并锁定配置文件，然后锁定 Carrier Bundles 四个共享目录。请确认检测结果无误。")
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
                    onApply: { apply(profile: $0, toSlot: $1) }
                )
            }
            .onAppear { refreshLockStatus() }
            .task {
                // 已激活设备每次进入主页补报一次，后台按机器码去重。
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
            slotConfigSection(1)
            slotConfigSection(2)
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

    private var configuredCards: Int {
        [slot1, slot2].filter { $0.mccmnc.count == 5 }.count
    }

    private var lockedCards: Int {
        // v20 模式：按 slot 读取 BundleLinks 链接是否已指向 QPE（由 refreshLockStatus 更新）
        [(slot1.mccmnc.count == 5 && slot1FileLocked), (slot2.mccmnc.count == 5 && slot2FileLocked)]
            .filter { $0 }.count
    }

    private var dirAllLocked: Bool {
        dirLockedCount == service.carrierDirectoryPaths.count
    }

    private var allLocked: Bool {
        configuredCards > 0 && lockedCards == configuredCards && dirAllLocked
    }

    private var hasAnyLock: Bool {
        slot1FileLocked || slot2FileLocked || dirLockedCount > 0
    }

    private var statusTitle: String {
        if allLocked { return "已锁定" }
        if hasAnyLock { return "部分锁定" }
        return "未锁定"
    }

    private var statusBadge: String {
        if allLocked { return "已锁定" }
        if hasAnyLock { return "部分锁定" }
        return "待锁定"
    }

    private var statusColor: Color {
        allLocked ? .green : (hasAnyLock ? .orange : .gray)
    }

    private var statusDetail: String {
        let c1 = slot1.mccmnc.count != 5 ? "卡1未配置" : (slot1FileLocked ? "卡1已锁" : "卡1未锁")
        let c2 = slot2.mccmnc.count != 5 ? "卡2未配置" : (slot2FileLocked ? "卡2已锁" : "卡2未锁")
        return "\(c1) · \(c2)"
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
            Text("扫描后在结果里点「填到卡1 / 填到卡2」，两张卡分别填入各自配置，互不覆盖。")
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

    /// 卡1 / 卡2 各自独立的配置 + 锁定 / 还原按钮
    @ViewBuilder
    private func slotConfigSection(_ s: Int) -> some View {
        let cfg = Binding<SlotConfig>(
            get: { s == 1 ? self.slot1 : self.slot2 },
            set: { v in if s == 1 { self.slot1 = v } else { self.slot2 = v } }
        )
        SlotConfigSection(
            slot: s,
            config: cfg,
            busy: busy,
            activated: activated,
            fileLocked: s == 1 ? slot1FileLocked : slot2FileLocked,
            onLock: { pendingSlot = s; showLockConfirm = true },
            onRestore: { pendingSlot = s; showRestoreConfirm = true }
        )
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
                    if found.isEmpty {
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

    /// 把某个候选配置填到指定卡位（卡1 / 卡2 各自独立，互不覆盖）
    private func apply(profile: CarrierProfile, toSlot s: Int) {
        // mnc 是 3 位（如 011），mcc 固定 460 → 拼成 5 位 PLMN 供 v20 模式使用
        let plmn = profile.mnc.isEmpty ? "" : ("460" + profile.mnc)
        if s == 1 {
            if !plmn.isEmpty { slot1.mccmnc = plmn }
            slot1.mnc = profile.mnc
            slot1.plistPath = profile.path
        } else {
            if !plmn.isEmpty { slot2.mccmnc = plmn }
            slot2.mnc = profile.mnc
            slot2.plistPath = profile.path
        }
        detectError = nil
        refreshLockStatus()
    }

    /// 从文件系统回读两张卡的 v20 锁定状态（BundleLinks 链接是否指向 QPE）
    private func refreshLockStatus() {
        DispatchQueue.global(qos: .utility).async {
            let f1 = service.isV20Locked(slot: 1)
            let f2 = service.isV20Locked(slot: 2)
            let dir = service.currentLockStatus(plistPath: nil).dirLockedCount
            DispatchQueue.main.async {
                self.slot1FileLocked = f1
                self.slot2FileLocked = f2
                self.dirLockedCount = dir
            }
        }
    }

    // MARK: - 执行操作（按卡位使用各自配置）

    private func performLock() {
        let s = pendingSlot
        let cfg = s == 1 ? slot1 : slot2
        guard activated else {
            result = "✗ 请先激活软件后再锁定。"
            return
        }
        // v20 模式主入参：5 位 MCC+MNC
        let plmn = cfg.mccmnc
        guard plmn.count == 5, plmn.allSatisfy({ $0.isNumber }) else {
            result = "✗ 卡\(s)的 MCC+MNC 需为 5 位数字（如电信 46011 / 联通 46001 / 移动 46000）。"
            return
        }
        busy = true
        result = nil
        DispatchQueue.global(qos: .userInitiated).async {
            // 按 v20（官方 2.0）方式：整份 carrier 配置替换 + IMS 键写入 + 符号链接重指向
            let res = service.lockV20(slot: s, mccmnc: plmn)
            var text = res.ok ? "✓ 卡\(s)锁定完成（v20 方式）" : "✗ 卡\(s)锁定失败"
            text += "\nPLMN：\(res.mccmnc.isEmpty ? "—" : res.mccmnc)" + (res.domain.isEmpty ? "" : "　域名：\(res.domain)")
            text += "\n\n执行过程：\n" + res.steps.map { "  · \($0)" }.joined(separator: "\n")
            text += "\n\n" + res.detail
            DispatchQueue.main.async {
                self.busy = false
                self.result = text
                self.refreshLockStatus()
            }
        }
    }

    private func performRestore() {
        let s = pendingSlot
        guard activated else {
            result = "✗ 请先激活软件后再还原。"
            return
        }
        busy = true
        result = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let res = service.restoreV20(slot: s)
            var text = res.ok ? "✓ 卡\(s)还原完成（v20 方式）" : "✗ 卡\(s)还原失败"
            text += "\n\n执行过程：\n" + res.steps.map { "  · \($0)" }.joined(separator: "\n")
            text += "\n\n" + res.detail
            DispatchQueue.main.async {
                self.busy = false
                self.result = text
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
                for st in res.directoryStatuses where !st.ok {
                    text += "\n  ✗ \(st.name)：\(st.detail)"
                }
                text += "\n\n每个配置使用其文件名对应的运营商代码，卡1卡2互不串台。请重启设备生效。"
                r = text
            } catch {
                r = "✗ 失败：\(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                self.busy = false
                self.result = r
                if ok { self.refreshLockStatus() }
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

    private func statusLine(_ s: CarrierDirLockStatus, locked: Bool) -> String {
        if s.ok {
            return "  ✓ \(s.name)：\(locked ? "已锁定" : "已解锁")"
        }
        return "  ✗ \(s.name)：\(s.detail)"
    }
}

// MARK: - 单个卡槽配置区（卡1 / 卡2 各一份，互不覆盖）

private struct SlotConfigSection: View {
    let slot: Int
    @Binding var config: SlotConfig
    let busy: Bool
    let activated: Bool
    let fileLocked: Bool
    let onLock: () -> Void
    let onRestore: () -> Void

    var body: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: fileLocked ? "lock.fill" : "lock.open")
                    .foregroundStyle(fileLocked ? .green : .secondary)
                Text(fileLocked ? "配置文件已锁定" : "配置文件未锁")
                    .font(.caption)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("运营商 MCC+MNC（5 位，官方 v2.0 方式）").font(.caption).foregroundStyle(.secondary)
                TextField("电信 46011 / 联通 46001 / 移动 46000", text: $config.mccmnc)
                    .keyboardType(.numberPad)
                    .font(.system(.body, design: .monospaced))
            }
            .padding(.vertical, 2)

            HStack(spacing: 10) {
                Button {
                    onLock()
                } label: {
                    HStack {
                        Spacer()
                        if busy { ProgressView() }
                        Text("锁定卡\(slot)").fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(busy || !activated || config.mccmnc.count != 5)

                Button {
                    onRestore()
                } label: {
                    HStack {
                        Spacer()
                        Text("还原卡\(slot)").fontWeight(.semibold)
                        Spacer()
                    }
                }
                .foregroundStyle(.orange)
                .disabled(busy || !activated)
            }
        } header: {
            Text("卡\(slot)配置（独立）")
        } footer: {
            Text("按官方 v2.0 方式：整份替换 carrier 配置并写入 IMS 注册键，比只加三键更完整，可出高清语音。")
        }
    }
}

// MARK: - 检测结果弹窗（每个配置可分别填到卡1或卡2）

private struct DetectResultSheet: View {
    @Binding var isPresented: Bool
    let profiles: [CarrierProfile]
    let diagText: String
    let onApply: (CarrierProfile, Int) -> Void

    private var newestVersion: Int {
        profiles.first?.versionNumber ?? 0
    }

    var body: some View {
        List {
            Section {
                Text("每个配置下面有「填到卡1」「填到卡2」两个按钮：卡插电信就把电信配置填到对应卡位，两张卡互不覆盖。带「卡N在用」的是系统识别到当前正在使用的卡位。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("候选配置") {
                ForEach(profiles) { p in
                    VStack(alignment: .leading, spacing: 8) {
                        profileRow(p)
                        HStack(spacing: 10) {
                            Button {
                                onApply(p, 1)
                            } label: {
                                Label("填到卡1", systemImage: "1.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            Button {
                                onApply(p, 2)
                            } label: {
                                Label("填到卡2", systemImage: "2.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, 4)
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
