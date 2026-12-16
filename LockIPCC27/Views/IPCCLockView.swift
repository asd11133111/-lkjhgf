//
//  IPCCLockView.swift
//  UnlockedIPCC
//
//  主界面（默认页）：IPCC 锁定面板。
//  卡1 / 卡2 各有独立的 MNC 与配置路径，互不覆盖，可分别锁定 / 还原。
//  另保留「一键锁定（我的卡+全部目录）」：只给填好的卡位写 IMS 代码，然后锁 Carrier Bundles 下全部文件；不扫描、不改其他配置内容。右上角钥匙入口进入软件激活。
//

import SwiftUI

/// 单个卡槽的可编辑配置，两卡各自独立保存
/// 锁定采用保守方式：只在真实配置文件里加 IMS 三键，不替换配置、不改符号链接
/// - mnc / plistPath：锁定与还原的主入参
/// - mccmnc：兼容字段（当前锁定流程不使用）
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
    @State private var dirDetails: [CarrierDirLockDetail] = []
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
                Text("将只在卡\(pendingSlot)当前在用的 carrier 配置文件里写入 IMS 注册代码（高清语音所需），并只锁定该文件。不会替换配置、不改符号链接，不影响通话。请确认该卡 MNC 与路径无误。")
            }
            .alert("确认还原卡\(pendingSlot)？", isPresented: $showRestoreConfirm) {
                Button("取消", role: .cancel) {}
                Button("还原", role: .destructive) { performRestore() }
            } message: {
                Text("将解除卡\(pendingSlot)配置文件的锁定，并把该文件恢复到锁定前的原始状态。")
            }
            .alert("确认锁定 Carrier Bundles 全部文件？", isPresented: $showDirLockConfirm) {
                Button("取消", role: .cancel) {}
                Button("锁定", role: .destructive) { performDirectoryLock(locked: true) }
            } message: {
                Text("将给 Carrier Bundles 目录下的所有子目录和文件加 UF_IMMUTABLE 只读标志，防止 OTA 覆盖。不修改任何文件内容。（符号链接自动跳过）")
            }
            .alert("确认解锁 Carrier Bundles 全部文件？", isPresented: $showDirUnlockConfirm) {
                Button("取消", role: .cancel) {}
                Button("解锁", role: .destructive) { performDirectoryLock(locked: false) }
            } message: {
                Text("将解除 Carrier Bundles 目录下所有子目录和文件的 UF_IMMUTABLE 只读标志。不修改任何文件内容。")
            }
            .alert("确认锁定我的卡+全部目录？", isPresented: $showLockAllConfirm) {
                Button("取消", role: .cancel) {}
                Button("锁定", role: .destructive) { performLockAll() }
            } message: {
                Text("只给上面卡1、卡2 填好的那两个配置文件写入 IMS 注册代码（有几张写几张），然后锁住 Carrier Bundles 下所有文件。其他配置文件的内容一律不动。请确认卡位无误。")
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
            lockAllButtonSection
            directorySection
            dirDetailSection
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
        [slot1, slot2].filter { !$0.plistPath.isEmpty }.count
    }

    private var lockedCards: Int {
        [(!slot1.plistPath.isEmpty && slot1FileLocked), (!slot2.plistPath.isEmpty && slot2FileLocked)]
            .filter { $0 }.count
    }

    private var dirAllLocked: Bool {
        dirLockedCount > 0 && dirLockedCount == service.carrierDirectoryPaths.count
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
        let c1 = slot1.plistPath.isEmpty ? "卡1未配置" : (slot1FileLocked ? "卡1已锁" : "卡1未锁")
        let c2 = slot2.plistPath.isEmpty ? "卡2未配置" : (slot2FileLocked ? "卡2已锁" : "卡2未锁")
        return "\(c1) · \(c2) · 目录 \(dirLockedCount)/\(service.carrierDirectoryPaths.count)"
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
                    Text(busy ? "正在锁定…" : "一键锁定（我的卡+全部目录）")
                        .fontWeight(.semibold)
                    Spacer()
                }
            }
            .disabled(busy || !activated)
        } footer: {
            Text(activated ? "只给填好的卡位写 IMS 代码（有几张写几张），再锁住 Carrier Bundles 下全部文件；其他配置内容不动。" : "请先激活软件后再执行锁定。")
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
                    Text("锁定全部目录文件")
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
                    Text("解锁全部目录文件")
                        .fontWeight(.semibold)
                    Spacer()
                }
                .foregroundStyle(.orange)
            }
            .disabled(busy || !activated)
        } header: {
            Text("Carrier Bundles 全部文件锁")
        } footer: {
            Text("递归锁住 Carrier Bundles 下所有子目录和文件（BundleLinks、ICCIDCache、Library、Overlay 及其内容），防止 OTA 覆盖。符号链接自动跳过。不改写任何文件内容。")
        }
    }

    /// Carrier Bundles 下每个文件/目录的真实锁定状态，逐项回读，供确认是否锁成功
    private var dirDetailSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text("目录锁定状态（逐项回读）").fontWeight(.semibold)
                    Text("已锁 \(dirDetails.filter { $0.locked }.count) / \(dirDetails.count) · 点刷新重新读取")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    refreshLockStatus()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
            }

            if dirDetails.isEmpty {
                Text("未读取到目录条目，点右上角刷新重试。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(dirDetails) { d in
                    HStack(spacing: 10) {
                        Image(systemName: d.locked ? "lock.fill" : "lock.open")
                            .foregroundStyle(d.locked ? .green : .secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(d.name)
                                    .font(.system(.footnote, design: .monospaced))
                                if d.isDirectory {
                                    Text("目录")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Text(d.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Text(d.locked ? "已锁" : "未锁")
                            .font(.caption2).fontWeight(.semibold)
                            .foregroundStyle(d.locked ? .green : .orange)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("Carrier Bundles 目录逐项状态")
        } footer: {
            Text("绿色锁=已加只读标志（防 OTA），橙色开锁=未锁。符号链接自动跳过。锁定后点右上角刷新即可确认是否全部锁上。")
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

    /// 从文件系统回读两张卡配置文件的真实锁定状态（UF_IMMUTABLE）
    private func refreshLockStatus() {
        let p1 = slot1.plistPath
        let p2 = slot2.plistPath
        DispatchQueue.global(qos: .utility).async {
            let f1 = p1.isEmpty ? false : service.isUserImmutable(at: p1)
            let f2 = p2.isEmpty ? false : service.isUserImmutable(at: p2)
            let dirs = service.currentLockStatus(plistPath: nil).dirLockedCount
            let details = service.directoryLockDetails()
            DispatchQueue.main.async {
                self.slot1FileLocked = f1
                self.slot2FileLocked = f2
                self.dirLockedCount = dirs
                self.dirDetails = details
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
        // 保守模式：在检测到的真实配置文件里写入 IMS 注册代码，只锁该文件
        guard !cfg.mnc.isEmpty, !cfg.plistPath.isEmpty else {
            result = "✗ 卡\(s)的 MNC 或配置文件路径为空，请先点「自动检测」并填到卡\(s)。"
            return
        }
        busy = true
        result = nil
        let path = cfg.plistPath
        let mnc = cfg.mnc
        DispatchQueue.global(qos: .userInitiated).async {
            let r: String
            do {
                let res = try service.lockSafe(plistPath: path, mnc: mnc)
                var text = "✓ 卡\(s)锁定完成"
                text += "\n文件：\(res.plistPath)"
                text += "\n配置文件锁：\(res.fileLocked ? "已生效" : "未生效")"
                text += "\n\n写入内容：\n" + res.writtenKeys.joined(separator: "\n")
                text += "\n\n仅在原配置文件里加 IMS 键，未替换配置、未改符号链接、未锁目录，通话不受影响。"
                text += "\n请重启设备使高清语音生效。"
                if let warning = res.warning { text += "\n\n⚠️ \(warning)" }
                r = text
            } catch {
                r = "✗ 卡\(s)锁定失败：\(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                self.busy = false
                self.result = r
                self.refreshLockStatus()
            }
        }
    }

    private func performRestore() {
        let s = pendingSlot
        let cfg = s == 1 ? slot1 : slot2
        guard activated else {
            result = "✗ 请先激活软件后再还原。"
            return
        }
        guard !cfg.plistPath.isEmpty else {
            result = "✗ 卡\(s)的配置文件路径为空，请先点「自动检测」并填到卡\(s)。"
            return
        }
        busy = true
        result = nil
        let path = cfg.plistPath
        DispatchQueue.global(qos: .userInitiated).async {
            let r: String
            do {
                let res = try service.restore(plistPath: path)
                let source = res.restoredFromBackup ? "已从备份恢复到锁定前的原始状态" : "未找到备份，已移除 IMS 注册键（尽力还原）"
                var text = "✓ 卡\(s)还原成功"
                text += "\n文件：\(res.plistPath)"
                text += "\n配置文件已解锁：\(res.unlocked)"
                text += "\n方式：\(source)"
                text += "\n\n请重启设备生效。"
                r = text
            } catch {
                r = "✗ 卡\(s)还原失败：\(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                self.busy = false
                self.result = r
                self.refreshLockStatus()
            }
        }
    }

    /// 一键锁定（我的卡+全部目录）：只给卡1/卡2 填好的配置文件写 IMS（各用自己的 MNC），再锁 Carrier Bundles 全部文件。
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
                // 只锁定用户填到卡1 / 卡2 的那两个配置文件，不扫描、不锁其他配置
                let chosen = [(1, slot1), (2, slot2)].filter { !$0.1.plistPath.isEmpty }
                guard !chosen.isEmpty else {
                    throw IPCCDetectError.noCarrierFile(detector.overlayDir)
                }
                let list: [CarrierProfile] = chosen.map { slotNo, cfg in
                    let name = (cfg.plistPath as NSString).lastPathComponent
                    return CarrierProfile(
                        path: cfg.plistPath, name: name, mnc: cfg.mnc,
                        board: "", version: "", isDefault: false, inUseSlot: slotNo
                    )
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
                text += "\n\nCarrier Bundles 全部文件：\(dirOK)/\(res.directoryStatuses.count) 已锁定"
                for st in res.directoryStatuses where !st.ok {
                    text += "\n  ✗ \(st.name)：\(st.detail)"
                }
                text += "\n\n只处理了上面填好的卡位配置，其他配置文件未改动。请重启设备生效。"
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
            let title = locked ? "Carrier Bundles 全部文件锁定完成" : "Carrier Bundles 全部文件解锁完成"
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
                Text("运营商 MNC（3 位）").font(.caption).foregroundStyle(.secondary)
                TextField("电信 011 / 联通 001 / 移动 000", text: $config.mnc)
                    .keyboardType(.numberPad)
                    .font(.system(.body, design: .monospaced))
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text("配置文件路径（自动检测填入）").font(.caption).foregroundStyle(.secondary)
                TextField("…/Overlay/device+carrier+….plist", text: $config.plistPath)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .font(.system(.footnote, design: .monospaced))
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
                .disabled(busy || !activated || config.mnc.isEmpty || config.plistPath.isEmpty)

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
            Text("只在当前在用的 carrier 配置文件里加 IMS 注册键，不替换配置、不改符号链接，不影响通话。改完重启生效。")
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
