# 在 GitHub 上自动编译出 IPA

这套配置让 GitHub 的 macOS 虚拟机帮你编译签名，产出可安装的 IPA。**你不需要 Mac**，但需要一份 Apple 签名材料。

## 先说清楚：你必须自己准备的东西

我无法替你完成，也没有权限替你做：

1. **Apple 开发者账号**
   - 免费 Apple ID 也行，但签出的 IPA **7 天过期**，且最多绑 3 台设备；
   - 付费账号（¥688/年）签出的 IPA 一年有效。
2. **签名证书（.p12）**：从 Apple Developer 或 Xcode 导出，需要证书密码。
3. **设备 UDID**：要把你手机的 UDID 注册到开发者账号（免费账号在 Xcode 里注册）。
4. **一个 GitHub 仓库**：**建议私有**（见文末风险提示）。

没有这些，任何人都没法给你一个"装上就能长期用"的 IPA —— 这是 Apple 的签名机制决定的，不是技术问题。

## 操作步骤

### 1. 建仓库并上传源码
- 在 GitHub 新建一个 **Private** 仓库（不要放 README / LICENSE，留空即可）；
- 本目录已初始化好本地 git 仓库并提交。二选一上传：
  - **一键脚本（推荐）**：在本目录运行 `bash push-to-github.sh`，按提示输入仓库地址和 Token，脚本自动推送且不在配置里残留 Token；
  - **手动**：`git remote add origin <仓库地址>` 然后 `git push -u origin master`。
- 仓库地址形如 `https://github.com/你的用户名/仓库名.git`；Token 需勾选 `repo` 权限（GitHub → Settings → Developer settings → Personal access tokens）。
- 推送到 `master` 会自动触发一次编译；若还没配 Secrets，等第 2 步配好后到 Actions 手动重跑即可。

### 2. 配置 Secrets
仓库 → `Settings` → `Secrets and variables` → `Actions` → `New repository secret`，依次添加：

| Secret 名称 | 值 | 怎么拿 |
|---|---|---|
| `TEAM_ID` | 你的开发者 Team ID（10 位，如 `ABCDE12345`） | Apple Developer 后台 Membership 页 |
| `BUNDLE_ID` | 应用包名，如 `com.yourname.lockipcc27` | 自定义，需与证书 App ID 匹配 |
| `CERT_P12_BASE64` | 证书 p12 文件的 base64 文本 | 终端执行 `base64 -i cert.p12 \| tr -d '\n'` |
| `CERT_PASSWORD` | 导出 p12 时设的密码 | 你自己设的 |

### 3. 触发编译
- 仓库 → `Actions` 标签 → 左侧选 `Build LockIPCC27 IPA` → `Run workflow`；
- 等待 5–15 分钟，job 变绿后在 Artifacts 里下载 `LockIPCC27-IPA`。

### 4. 安装到手机
把 IPA 用AltStore / Sideloadly / 爱思助手等工具侧载到你的设备。

## 可能遇到的问题

- **编译报错**：源码未在真机编译环境验证过。若 `xcodebuild` 报错，把 Actions 日志发给我，我帮你改源码。这是最可能需要来回调整的一步。
- **签名失败**：确认 `TEAM_ID` / `BUNDLE_ID` / 证书三者匹配，且设备 UDID 已注册。
- **Xcode 版本**：workflow 里选了 `Xcode_16.2`，如 GitHub 已更新，脚本会自动回退到机器上最新的 Xcode。

## 重要风险提示

- 本工程包含 **hotd0g 沙盒逃逸代码（未修复 0day，GPL-3.0）**。把它放进公开仓库、或对该技术做传播，可能违反 GitHub 服务条款与当地法律。务必使用**私有仓库**，且仅用于自有或书面授权的设备做安全研究。
- 激活码界面里的设备信息（机型 / 版本 / 序列号）目前是**演示数据**。真要按激活码查询真实设备信息，需要自建服务端做校验与绑定，并遵守隐私法规 —— 这超出了静态原型的范围。
