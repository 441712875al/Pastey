# Pastey

Pastey 是 macOS 菜单栏剪贴板管理器。你可以搜索、预览和固定剪贴板历史，也可以截图、添加标注，并将图片贴在其他窗口上方。

[下载安装包](https://github.com/441712875al/Pastey/releases/latest) · [更新日志](CHANGELOG.md)

| 剪贴板历史 | 截图编辑器 |
| --- | --- |
| ![剪贴板历史面板](docs/screenshots/popup.png) | ![截图标注工具](docs/screenshots/editor.png) |

## 安装

Pastey 支持 macOS 14 及以上版本，Universal 2 安装包同时支持 Apple Silicon 和 Intel。下载最新 Release 的 macOS ZIP，解压后将 `Pastey.app` 拖入「应用程序」，打开后可从菜单栏访问。

v0.3.3 及更早的安装包使用临时代码签名，macOS 可能会拦截。公证版本发布前，可以使用下文的源码构建步骤。

### 权限与数据

- **辅助功能**用于将历史条目直接粘贴到其他应用。你可以在「系统设置 → 隐私与安全性 → 辅助功能」中授权。普通复制可以直接使用。
- **屏幕录制**用于快捷截图。首次使用截图功能时，按 macOS 提示授权。如果系统要求，授权后重新打开 Pastey。
- 历史和设置保存在本机的 `~/Library/Application Support/Pastey`。你可以在设置中限制历史条数、暂停记录，或按应用和规则忽略内容。

## 使用

| 操作 | 默认快捷键或入口 |
| --- | --- |
| 打开 / 关闭历史面板 | `⇧⌘C` 或点击菜单栏图标 |
| 搜索和选择 | 直接输入搜索词，用 `↑` / `↓`（或 `⌃P` / `⌃N`）选择条目 |
| 快速粘贴第 1–9 项 | `⌘1` … `⌘9`（配合 `⇧⌘1` … `⇧⌘9` 为纯文本） |
| 粘贴或复制 | `⏎` 执行默认粘贴/复制，`⇧⏎` 纯文本粘贴/复制，`⌘⏎` 仅复制（或强制粘贴） |
| 快速查看预览 | `⌘Y` 打开/关闭预览（预览中按 `Space` 或 `Esc` 返回） |
| 固定或删除单条记录 | `⌘P` 固定或取消固定，`⌘⌫` 删除当前选中条目 |
| 快捷截图 | `⌃⇧⌘S`，可在设置中选择区域、窗口或全屏 |
| 标注或贴图 | 截图编辑器提供图形、画笔、马赛克和文字工具（`1`–`6` 切换），点击「贴图」可将图片置顶 |
| 打开偏好设置 | `⌘,` 或右键菜单栏图标 |

历史支持文本、富文本、图片和文件，并可切换模糊、精确或正则搜索。历史和截图的全局快捷键可在设置中更改。

## 开发

构建环境需要 Xcode 26 及以上版本，以及 `rustup` 管理的 Rust 工具链。Rust 最低版本见 `engine/Cargo.toml`。

```bash
make bundle
open dist/Pastey.app
make test
```

- `engine/` 是 Rust 引擎，负责监听剪贴板、存储历史和搜索。
- `ui/Sources/PasteyUI/` 是 SwiftUI / AppKit 前端，负责面板、设置、截图和贴图。
- `scripts/bundle.sh` 构建并组装 `dist/Pastey.app`。引擎和前端通过本地 JSON 行协议通信。

运行界面自测时可用临时目录隔离数据。自测使用独立的剪贴板。

```bash
PASTEY_DATA_DIR="$(mktemp -d)" PASTEY_DEMO=1 PASTEY_UITEST=1 dist/Pastey.app/Contents/MacOS/Pastey
```

欢迎通过 GitHub Issues 报告问题，或提交 Pull Request。报告问题时可附 Pastey 版本、macOS 版本和复现步骤。提交前请运行 `make test` 与 `make bundle`。

## 发布

维护者更新 `scripts/Info.plist` 中的版本和构建号、`engine/Cargo.toml` 与 `engine/Cargo.lock` 中的版本，并在 `CHANGELOG.md` 新增对应版本的二级标题和更新说明。提交后推送 `vX.Y.Z` 格式的标签。GitHub Actions 会构建 Universal 2 安装包，在通过签名、公证和 Gatekeeper 验证后，将 ZIP 和 SHA-256 校验文件上传到 GitHub Release。Release 正文取自对应版本的更新说明。

在仓库的「Settings → Secrets and variables → Actions」中配置以下发布凭据。公证失败或缺少凭据时，可以修正配置后重新运行对应标签的工作流。

| Secret | 用途 |
| --- | --- |
| `APPLE_CERTIFICATE_BASE64` | Developer ID Application 证书及其私钥导出的 `.p12`，经 Base64 编码 |
| `APPLE_CERTIFICATE_PASSWORD` | `.p12` 的导出密码 |
| `APPLE_ID` | 有公证权限的 Apple 账户 |
| `APPLE_TEAM_ID` | Apple Developer 团队 ID |
| `APPLE_APP_SPECIFIC_PASSWORD` | 用于公证的 App 专用密码 |

## 许可证

[MIT](LICENSE)
