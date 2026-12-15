//
//  FileBrowserView.swift
//  UnlockedIPCC
//
//  文件浏览器主界面，对应原 App 的 FileBrowserView。
//  支持：路径输入、目录浏览、锁定/解锁、权限编辑、新建符号链接、
//  用 Plist 编辑器打开文件、删除。
//

import SwiftUI

struct FileBrowserView: View {
    @State private var pathInput: String = "/private/var/mobile/Library"
    @State private var currentPath: String = "/private/var/mobile/Library"
    @State private var items: [FSItem] = []
    @State private var pathStack: [String] = []
    @State private var errorMessage: String?

    // 弹出层
    @State private var selectedForAttributes: FSItem?
    @State private var showNewSymlink = false
    @State private var showPlistEditor = false
    @State private var showActivation = false
    @State private var showIPCCLock = false
    @State private var plistPath: String = ""

    private let fs = FileSystemService.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 路径输入栏
                HStack {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                    TextField("完整路径，例如 /var/mobile/Library", text: $pathInput)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .onSubmit { navigate(to: pathInput) }
                    Button("前往") { navigate(to: pathInput) }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal)

                Text(currentPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.top, 4)

                Divider()

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }

                // 文件列表
                List {
                    if !pathStack.isEmpty {
                        Button {
                            goUp()
                        } label: {
                            Label(".. 返回上级", systemImage: "arrow.up.backward")
                        }
                    }
                    ForEach(items) { item in
                        FileRow(item: item)
                            .contentShape(Rectangle())
                            .onTapGesture { open(item) }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    delete(item)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button {
                                    selectedForAttributes = item
                                } label: {
                                    Label("属性与权限", systemImage: "slider.horizontal.3")
                                }
                                Button {
                                    toggleLock(item)
                                } label: {
                                    Label(item.isLocked ? "解锁" : "锁定",
                                          systemImage: item.isLocked ? "lock.open" : "lock")
                                }
                                if fs.isPlist(item.path) {
                                    Button {
                                        plistPath = item.path
                                        showPlistEditor = true
                                    } label: {
                                        Label("用 Plist 编辑器打开", systemImage: "doc.text")
                                    }
                                }
                            }
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("文件浏览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        NavigationLink {
                            IPCCLockView()
                        } label: {
                            Label("一键锁 IPCC", systemImage: "lock.shield")
                        }
                        Button {
                            showActivation = true
                        } label: {
                            Label("软件激活", systemImage: "key")
                        }
                        Button {
                            showNewSymlink = true
                        } label: {
                            Label("新建符号链接", systemImage: "link")
                        }
                        Button {
                            refresh()
                        } label: {
                            Label("刷新", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .task { refresh() }
            .sheet(item: $selectedForAttributes) { item in
                FileAttributesSheet(item: item) { refresh() }
            }
            .sheet(isPresented: $showNewSymlink) {
                NewSymlinkSheet(currentPath: currentPath) { refresh() }
            }
            .sheet(isPresented: $showPlistEditor) {
                PlistEditorView(path: plistPath)
            }
            .sheet(isPresented: $showActivation) {
                NavigationStack { ActivationView() }
            }
        }
    }

    // MARK: 行为

    private func FileRow(item: FSItem) -> some View {
        HStack {
            Image(systemName: item.isSymlink ? "link" : (item.isDirectory ? "folder.fill" : "doc.fill"))
                .foregroundStyle(item.isDirectory ? .blue : .secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.body)
                Text("\(item.symbolicMode)  \(item.displaySize)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if item.isLocked {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
            }
            if item.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    private func navigate(to path: String) {
        pathInput = path
        if fs.exists(path) {
            pathStack.append(currentPath)
            currentPath = path
            refresh()
        } else {
            errorMessage = "路径不存在或无权限访问：\(path)"
        }
    }

    private func goUp() {
        guard let parent = pathStack.popLast() else { return }
        currentPath = parent
        pathInput = parent
        refresh()
    }

    private func open(_ item: FSItem) {
        if item.isDirectory {
            pathStack.append(currentPath)
            currentPath = item.path
            pathInput = item.path
            refresh()
        } else if fs.isPlist(item.path) {
            plistPath = item.path
            showPlistEditor = true
        } else {
            selectedForAttributes = item
        }
    }

    private func refresh() {
        do {
            items = try fs.listDirectory(at: currentPath)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            items = []
        }
    }

    private func toggleLock(_ item: FSItem) {
        do {
            try fs.setLocked(!item.isLocked, at: item.path)
            refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func delete(_ item: FSItem) {
        do {
            try fs.remove(at: item.path)
            refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
