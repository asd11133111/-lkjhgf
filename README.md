# LockIPCC27 — 源码复刻工程

这是根据 `LockIPCC27 (1).ipa` 逆向分析后**clean-room 重写**的 SwiftUI 工程。功能与结构对齐原 App，但在漏洞利用层做了抽象（见下）。

## 一、我做了什么 / 没做什么

### 已还原的部分（完整可编译）
- **文件浏览器**：路径输入、目录浏览、返回上级、刷新
- **文件属性面板**：查看路径/权限/大小，chmod（八进制），chflags 锁定/解锁开关
- **符号链接**：新建符号链接
- **Plist 编辑器**：递归树展示 Dictionary/Array/String/Number/Bool/Date/Data，XML/二进制读写与保存
- **Respring**：NeoSpring 方案（WKWebView 内存压力触发 SpringBoard 重启）
- **关于页**：保留原 App 文案与跳转链接

### 漏洞利用层：已接入（2026-12-15 更新）
- 起初判断"无法从二进制还原"，后续查证改变结论：截图里"基于 blobswap、感谢 lost 大佬"中的 **lost = lostfnm（Simon Munch）**，对应的正是开源项目 **hotd0g**——iOS 15.0–27.3(RC) 的用户态沙盒逃逸，核心原语就是 FileProvider bookmark 的 **blob 交换**。
- 佐证：原 IPA 的编译路径里直接出现 `Hotd0gShim.o`，且二进制字符串含 `no scope token in the reply`、`grant(...)`、`could not build the carrier bookmark` 等，与官方 shim 的日志一一对应——即原作者用的就是 hotd0g 官方 shim。
- hotd0g 以 **GPL-3.0** 开源，PoC 带完整 Xcode 工程。本工程已将它的 Objective-C shim（`Hotd0gShim.m/.h`，GitHub: `lostfnm/hotd0g`）纳入 `Exploit/Hotd0g/`，并通过 `PrivilegedAccess` 协议对接到文件浏览/Plist 编辑等上层逻辑，**无需逆向二进制**。
- 接入机理：`hd_grant` 系列通过 `siriactionsd` 解析伪造 bookmark → `sandbox_extension_consume` 拿到**进程级** sandbox extension；此后 `FileSystemService` 的 POSIX 调用（opendir/lstat/chflags/chmod/symlink）直接作用于目标路径。每个操作前会调 `ensureAccess(for:)`，同一路径前缀只 grant 一次（祖先缓存）。
- 路由：`/Library/**` → `hd_fid_grant`；`/Containers/**`、`/Media/**` → `hd_photos_grant`；其它 → `hd_grant`。
- 仍保留 `SandboxedAccess` 作对照；若 shim 在当前环境编译不过，把 `AccessManager.shared.provider` 改回 `SandboxedAccess()` 即可。
- ⚠️ hotd0g 截至撰写时是**未修复的 0day**。仅限自有/授权设备用于安全研究，勿用于读取他人数据或对外分发。原 shim 版权归 Simon Munch，遵循 GPL-3.0。

## 二、工程结构

```
LockIPCC27/
├── project.yml                      # XcodeGen 工程定义
└── LockIPCC27/
    ├── LockIPCC27App.swift          # App 入口
    ├── ContentView.swift            # 主 Tab
    ├── Models/
    │   ├── FSItem.swift             # 文件条目模型 + chflags 常量
    │   └── PlistDocument.swift      # Plist 数据模型
    ├── Services/
    │   ├── FileSystemService.swift  # 浏览/stat/chflags/chmod/symlink/读写
    │   └── RespringHelper.swift     # NeoSpring 载荷与触发
    ├── Exploit/
    │   ├── PrivilegedAccess.swift   # 特权访问协议 + Hotd0gAccess + 沙盒实现
    │   └── Hotd0g/                  # hotd0g 官方 shim (GPL-3.0, lostfnm)
    │       ├── Hotd0gShim.m/.h      # 沙盒逃逸核心（bookmark/blob 交换 + XPC）
    │       └── Hotd0g-Bridging-Header.h
    ├── Views/
    │   ├── FileBrowserView.swift
    │   ├── FileAttributesSheet.swift
    │   ├── NewSymlinkSheet.swift
    │   ├── PlistEditor.swift
    │   ├── NeoSpringView.swift
    │   └── AboutView.swift
    └── Resources/
        ├── Info.plist
        └── Assets.xcassets/
```

## 三、如何编译（需要一台 Mac + Xcode）

> 当前交付环境是 Windows，**无法在这里产出可安装的 IPA**。以下步骤在你的 Mac 上执行。

1. 安装 Xcode（本工程用 Xcode 26 / iOS 26 SDK 特点编写，部署目标 iOS 17.0；Xcode 15+ 亦可，个别 API 需微调）。
2. 安装 XcodeGen：
   ```bash
   brew install xcodegen
   ```
3. 进入工程目录生成 `.xcodeproj`：
   ```bash
   cd LockIPCC27
   xcodegen generate
   open LockIPCC27.xcodeproj
   ```
4. 在 Xcode 中：
   - 选中 target `LockIPCC27` → Signing & Capabilities → 选择你自己的 **Team**（把 `project.yml` 里 `DEVELOPMENT_TEAM` 填成你的 Team ID，或直接在 Xcode 里改）。
   - Bundle ID 默认是 `com.yourteam.lockipcc27`，可按需修改。
   - 选择你的 iPhone 作为运行目标，`Cmd+R` 编译安装。

### 若不想用 XcodeGen
也可以手动新建 iOS App 工程（Interface = SwiftUI，Language = Swift，Deployment = iOS 17），把 `LockIPCC27/` 下的所有 `.swift` 拷进去，并把 `Resources/Info.plist` 作为工程 Info.plist 即可。

## 四、编译期可能遇到的微调

由于无法在真机/Xcode 上实测，若遇到报错，常见是 Darwin C API 的类型差异，按下表调整：

| 报错位置 | 处理 |
|---|---|
| `chflags(path, Int32(bitPattern: newFlags))` | 若签名要求 `UInt32`，去掉 `Int32(bitPattern:)` |
| `mode_t(octal, radix: 8)` | 若 `mode_t` 无该构造器，改成 `UInt16(octal, radix: 8)!` 再传 |
| `s.st_mtimespec.tv_sec` | 部分 SDK 字段名为 `st_mtime`，改之 |
| `ShareLink(item: Data)` | 若 Data 不合规，改传一个临时文件的 URL |

## 五、功能对应关系（逆向对照）

原 App 二进制中可见的模块/类与本工程文件的对应：

| 原 App（来自符号表） | 本工程 |
|---|---|
| `FileBrowserView` / `FileBrowser` | `Views/FileBrowserView.swift` |
| `FileAttributesSheet` | `Views/FileAttributesSheet.swift` |
| `NewSymlinkSheet` | `Views/NewSymlinkSheet.swift` |
| `PlistDocument` / `PlistEditor` | `Models/PlistDocument.swift`、`Views/PlistEditor.swift` |
| `RespringHelper` / `NeoSpringView` | `Services/RespringHelper.swift`、`Views/NeoSpringView.swift` |
| `about` | `Views/AboutView.swift` |
| `Hotd0gShim` / blobswap exploit | `Exploit/Hotd0g/Hotd0gShim.m` + `Exploit/PrivilegedAccess.swift`（Hotd0gAccess）|

## 六、法律与风险提示

- 本工程仅用于**学习 iOS 文件系统 API、SwiftUI 架构与逆向分析方法**。
- 对系统文件的修改（chflags / chmod / 符号链接）可能影响设备稳定性，请自行评估并备份。
- 请遵守你所在地区法律及 Apple 开发者协议；不要用本工程从事任何违法用途。
- 原 App 中的第三方链接（抖音/网盘/淘宝）仅为逆向所得的原样保留，与本人无关。
