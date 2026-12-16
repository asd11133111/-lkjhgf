//
//  ConfigInspectView.swift
//  UnlockedIPCC
//
//  「查看配置」页：读取并显示锁定后 carrier 配置文件里实际写入的内容，
//  重点展示 IMSConfig → SIM 的三个高清语音键的真实值，供用户确认"锁进去的是什么样"。
//  本页只读，不做任何写入 / 加锁操作。
//

import SwiftUI

/// 单个配置文件的解析结果
private struct ConfigInspectItem: Identifiable {
    let name: String
    let path: String
    let displayName: String
    let inUseSlot: Int?
    let fileLocked: Bool
    let carrierDomain: String?
    let impiFormat: String?
    let impuFormat: String?
    let hasIMSConfig: Bool
    let readError: String?
    let rawText: String?

    var id: String { path }

    /// 三个键是否都已写入且正确
    var imsComplete: Bool {
        guard let d = carrierDomain, let i = impiFormat, let u = impuFormat else { return false }
        return d.hasPrefix("ims.mnc") && d.hasSuffix(".3gppnetwork.org")
            && i == "imsi@carrierDomain" && u == "imsi@carrierDomain"
    }
}

struct ConfigInspectView: View {
    @State private var items: [ConfigInspectItem] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var expandedPath: String?

    private let detector = IPCCDetector.shared
    private let fs = FileSystemService.shared

    var body: some View {
        List {
            introSection
            if let errorText {
                Section {
                    Text(errorText).font(.caption).foregroundStyle(.orange)
                }
            }
            if items.isEmpty && !loading {
                Section {
                    Text("尚未读取到配置。点右上角刷新后显示。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(items) { item in
                configSection(item)
            }
        }
        .navigationTitle("查看配置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { load() } label: {
                    if loading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(loading)
            }
        }
        .task { load() }
    }

    private var introSection: some View {
        Section {
            Text("这里是锁定后配置文件的真实内容。每张卡已写入的高清语音键、是否加锁，都能在这里核对。本页不会修改任何文件。")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("说明")
        }
    }

    @ViewBuilder
    private func configSection(_ item: ConfigInspectItem) -> some View {
        Section {
            // 文件头：名称 + 在用卡标 + 锁状态
            HStack(spacing: 8) {
                Image(systemName: item.fileLocked ? "lock.fill" : "lock.open")
                    .foregroundStyle(item.fileLocked ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.displayName)
                            .font(.system(.subheadline, design: .monospaced))
                        if let slot = item.inUseSlot {
                            Text("卡\(slot)在用")
                                .font(.caption2).fontWeight(.semibold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.blue)
                                .clipShape(Capsule())
                        }
                    }
                    Text(item.name)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if item.imsComplete {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }

            if let err = item.readError {
                Text("读取失败：\(err)")
                    .font(.caption).foregroundStyle(.red)
            } else {
                // 三个关键键
                keyRow(title: "CarrierDomain", value: item.carrierDomain,
                       ok: item.carrierDomain?.hasPrefix("ims.mnc") == true)
                keyRow(title: "impiFormat", value: item.impiFormat,
                       ok: item.impiFormat == "imsi@carrierDomain")
                keyRow(title: "impuFormat", value: item.impuFormat,
                       ok: item.impuFormat == "imsi@carrierDomain")

                HStack {
                    Text("IMSConfig 层级")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(item.hasIMSConfig ? "存在" : "不存在")
                        .font(.caption)
                        .foregroundStyle(item.hasIMSConfig ? .green : .orange)
                }

                // 展开查看原始 plist 文本
                DisclosureGroup {
                    if let raw = item.rawText {
                        Text(raw)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.top, 4)
                    } else {
                        Text("无原始内容").font(.caption).foregroundStyle(.secondary)
                    }
                } label: {
                    Text("查看完整配置内容").font(.caption)
                }
            }
        } header: {
            Text(item.fileLocked ? "已锁定" : "未锁定")
        } footer: {
            Text(item.path).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func keyRow(title: String, value: String?, ok: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(ok ? .green : .orange)
                    .font(.caption)
                Text(title)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(ok ? "已写入" : "未写入")
                    .font(.caption2)
                    .foregroundStyle(ok ? .green : .orange)
            }
            if let value {
                Text(value)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
            } else {
                Text("（无此键）")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 读取逻辑

    private func load() {
        loading = true
        errorText = nil
        DispatchQueue.global(qos: .userInitiated).async {
            var newItems: [ConfigInspectItem] = []
            var err: String?
            do {
                let profiles = try detector.detect()
                for p in profiles {
                    let locked = isLocked(p.path)
                    var domain: String?
                    var impi: String?
                    var impu: String?
                    var hasIMS = false
                    var raw: String?
                    var readErr: String?
                    do {
                        let data = try fs.readDataPOSIX(at: p.path)
                        raw = String(data: data, encoding: .utf8)
                            ?? String(data: data, encoding: .isoLatin1)
                        var format = PropertyListSerialization.PropertyListFormat.xml
                        let obj = try PropertyListSerialization.propertyList(
                            from: data, options: [], format: &format)
                        if let root = obj as? [String: Any],
                           let ims = root["IMSConfig"] as? [String: Any] {
                            hasIMS = true
                            if let sim = ims["SIM"] as? [String: Any] {
                                domain = sim["CarrierDomain"] as? String
                                impi = sim["impiFormat"] as? String
                                impu = sim["impuFormat"] as? String
                            }
                        }
                    } catch {
                        readErr = error.localizedDescription
                    }
                    newItems.append(ConfigInspectItem(
                        name: p.name, path: p.path, displayName: p.displayName,
                        inUseSlot: p.inUseSlot, fileLocked: locked,
                        carrierDomain: domain, impiFormat: impi, impuFormat: impu,
                        hasIMSConfig: hasIMS, readError: readErr, rawText: raw
                    ))
                }
            } catch {
                err = error.localizedDescription
            }
            DispatchQueue.main.async {
                self.loading = false
                self.errorText = err
                self.items = newItems
            }
        }
    }

    private func isLocked(_ path: String) -> Bool {
        guard let flags = try? fs.flags(at: path) else { return false }
        return (flags & UInt32(FileFlags.userImmutable)) != 0
    }
}
