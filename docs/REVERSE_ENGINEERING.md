# Maccy 2.8.0 逆向分析报告（REA）

> 分析目标：`/Applications/Maccy.app`（`CFBundleIdentifier = org.p0deje.Maccy`，版本 `2.8.0`，build `63`）
> 分析工具：REA MCP（`open_binary` / `open_bundle_resources` / `inspect_macho` / `inspect_plist` / `inspect_artifact` / `inspect_file_strings` / `inspect_analysis_view` / `export_evidence_bundle`）
> 证据包：[`docs/rea-evidence.json`](rea-evidence.json)（9 条 REA Evidence 记录，已导出）
> 说明：本文严格区分 **观察（observed）**、**推断（inferred）** 与 **未知（unknown）**。目标内容（字符串、资源、plist）均作为数据对待。

---

## 1. 分析范围与限制

| 项目 | 结果 |
| --- | --- |
| 可执行文件 SHA-256 | `676958a599aaf82c8fd518ef3258467e808ab298ff472261ce8341006d511f38` |
| 文件大小 | 5,027,200 bytes（Mach-O universal，`x86_64` + `arm64`） |
| REA 绑定架构 | arm64 slice，容器偏移 `2555904`，大小 `2471296` |
| 授权/签名/加固 | 未在本次范围内深入分析（`inspect_signature` / `audit_release_exposure` 未调用） |
| 函数级反编译 | **未执行**：本机未配置 Ghidra / Hopper / IDA / Kuna，`binary_overview` 返回 `provider_unavailable`。安装反编译器需要用户批准，因此本次没有安装，也没有获得伪代码。 |
| 是否运行 Maccy | **否**。没有启动 Maccy，也没有抓取运行时粘贴板或 UI 行为；运行时行为来自随包文档、本地化字符串与二进制字符串的交叉验证。 |
| 本地字符串提取 | 对与 REA 相同 SHA-256 的二进制执行了 `strings -a` / `nm`（仅用于提速）；关键结论均可用 REA 证据与可复现命令复核。 |

### REA 证据索引

| Evidence ID | 操作 | 内容 |
| --- | --- | --- |
| `ev_93e7818545ca0a1c0d6710740dd3e6e15cd44bd2fd5132d90c42931e85a8788` | `inspect_macho` | 完整 Mach-O 检查（2 架构、62 条 load command、43 个依赖、5 个 segment、2 条 encryption 记录） |
| `ev_ac1a839643b0328d1323cf2aee73a65087b54a729e9e199fca1f535cca0eb1d0` | summary view | Mach-O 检查摘要（arm64、导入/导出统计、覆盖限制） |
| `ev_67c15234f04d36e82edbe1a2de9ed3c9c6dda3ebbaee6afa91a371257bacc655` | `macho/dependencies` 分页 | 43 个动态库依赖全量列表 |
| `ev_b9f32687d8ecefc44e9d305dc5917b8a17c8412684e9aaa75bc325eddf713a8c` | `inspect_plist` | `Contents/Info.plist` 解析结果 |
| `ev_021dc4e618783f45c4634718419720a0fd30af0138e6b5f0d549da1cfe041f3b` | `inspect_artifact` summary | App bundle 清单摘要：535 个节点 / 556 个 occurrence / 391 个文件，完整性矛盾 0 |
| `ev_283d69690ff088540a7d2712b1abb114f7d202a50bd07ef4dd3f9fd55c43c2eb` | `inspect_artifact` 父记录 | 上述清单的完整 Evidence |
| `ev_9e6b1f60bec770f9470cf8cac644ec0902f49f2543e693abe1d49ce229dd601d` | `inspect_file_strings` 父记录 | 整个二进制的可打印字符串（min_length=6） |
| `ev_edf630a0b1230342fb22f197a97b70d2f0bd42924c1e6e592c31826cd5a29f7c` | summary view | 28,675 条字符串（UTF-8 28,662；UTF-16LE 13） |
| — | `open_binary` | 绑定 `Maccy`，返回 SHA-256、格式 `mach-o-universal`、arm64 |

---

## 2. 应用形态与元数据（观察）

来自 `inspect_plist`（`ev_b9f326…`）：

- `CFBundleIdentifier = org.p0deje.Maccy`；`CFBundleName = Maccy`；`CFBundleExecutable = Maccy`
- `CFBundleShortVersionString = 2.8.0`，`CFBundleVersion = 63`
- `LSMinimumSystemVersion = 14.0`（macOS Sonoma 及以上）
- `LSUIElement = true`：无 Dock 图标，仅菜单栏图标
- `NSPrincipalClass = NSApplication`
- `SUFeedURL = https://raw.githubusercontent.com/p0deje/Maccy/master/appcast.xml`，`SUEnableDownloaderService` / `SUEnableInstallerLauncherService = true` → 使用 Sparkle 自动更新
- 导出 UTI `org.p0deje.Maccy.pin-reorder`（“Maccy Pin Reorder Type”）→ 固定项拖拽重排使用私有粘贴板类型
- `LSApplicationCategoryType = public.app-category.productivity`
- 版权：Alexey Rodionov

App bundle 资源（`inspect_artifact` + 本地目录观察）：

- 33 个 `.lproj` 本地化目录（含 `zh-Hans`、`zh-Hant` 等），包含 `Localizable.strings`、`GeneralSettings.strings`、`AppearanceSettings.strings`、`StorageSettings.strings`、`PinsSettings.strings`、`IgnoreSettings.strings`、`AdvancedSettings.strings`、`PreviewItemView.strings`
- `Defaults_Defaults.bundle`、`KeyboardShortcuts_KeyboardShortcuts.bundle`、`Settings_Settings.bundle`（Swift Package 资源包）
- `Metadata.appintents/extract.actionsdata`（App Intents 元数据）
- `Assets.car`、`AppIcon.icns`、`Write.caf`、`Knock.caf`（提示音）
- `appcast.xml`、`README.md`（随包附带完整 README）
- `Sparkle.framework`

---

## 3. 技术栈（观察 → 推断）

### 3.1 动态库依赖（`ev_67c152…`，全量 43 项）

系统框架：

- `AppKit`、`Foundation`、`CoreFoundation`、`CoreGraphics`、`CoreServices`、`QuartzCore`、`Carbon`、`ApplicationServices`、`Combine`、`ServiceManagement`
- `SwiftUI`、`SwiftData`、`AppIntents`、`UserNotifications`、`Vision`
- `libobjc.A.dylib`、`libSystem.B.dylib`、`libc++.1.dylib`

Swift 运行时（`/usr/lib/swift/libswift*.dylib`）：

- 强依赖（`LC_LOAD_DYLIB`）：`libswiftCore`、`libswiftCoreFoundation`、`libswiftDarwin`、`libswiftDispatch`、`libswiftObjectiveC`、`libswiftObservation`、`libswift_Concurrency`、`libswiftos`、`libswiftCoreGraphics`、`libswiftUniformTypeIdentifiers` 等
- 弱依赖（`LC_LOAD_WEAK_DYLIB`）：`AVFoundation`、`Accelerate`、`Compression`、`CoreAudio`、`CoreImage`、`CoreLocation`、`CoreMIDI`、`IOKit`、`Metal`、`QuartzCore`、`Spatial`、`XPC`、`simd` 等（SwiftUI/系统框架传递依赖，不能据此断定 Maccy 直接使用）

第三方 / 内嵌：

- `@rpath/Sparkle.framework/Versions/B/Sparkle`（2.10.0）→ 自动更新
- `KeyboardShortcuts_KeyboardShortcuts.bundle` 与符号 `KeyboardShortcuts.HotKey`、`RecorderCocoa`、`LocalEventMonitor` → 使用 sindresorhus/KeyboardShortcuts 实现全局快捷键录制与注册

### 3.2 Swift 源码文件路径（观察；嵌入字符串）

二进制中保留了 **78 个** `Maccy/*.swift` 源文件路径（Swift 运行时/调试元数据字符串）。按职责归类：

| 领域 | 源文件（节选） |
| --- | --- |
| 入口 / 状态 | `MaccyApp.swift`、`AppDelegate.swift`、`AppState.swift`、`NSApplication+Windows.swift` |
| 剪贴板 / 历史 | `Clipboard.swift`、`History.swift`、`HistoryItemDecorator.swift`、`HistoryItemView.swift`、`HistoryListView.swift`、`Storage.swift`、`Sorter.swift`、`Search.swift`、`Throttler.swift` |
| 弹出面板 | `Popup.swift`、`PopupPosition.swift`、`FloatingPanel.swift`、`ContentView.swift`、`HeaderView.swift`、`FooterView.swift`、`SearchFieldView.swift`、`PreviewItemView.swift`、`SlideoutController.swift` |
| 搜索实现线索 | 字符串 `fuse.search.queue`（推断使用 Fuse 模糊搜索库） |
| 键盘 | `KeyChord.swift`、`KeyShortcut.swift`、`KeyHandlingView.swift`、`KeyboardLayout.swift`、`ModifierFlags.swift`、`NavigationManager.swift`、`Select.swift`、`Delete.swift`、`Get.swift` |
| 固定项 / 粘贴栈 | `PinManager.swift`、`PinsView.swift`、`ItemEditorView.swift`、`PasteStack.swift`、`PasteStackView.swift`、`PasteStackPreviewView.swift` |
| 设置面板 | `GeneralSettingsPane.swift`、`AppearanceSettingsPane.swift`、`StorageSettingsPane.swift`、`IgnoreSettingsPane.swift`、`IgnoreApplicationsSettingsView.swift`、`IgnorePasteboardTypesSettingsView.swift`、`IgnoreRegexpsSettingsView.swift`、`AdvancedSettingsPane.swift` |
| 系统集成 | `Notifier.swift`、`SoftwareUpdater.swift`、`AppStoreReview.swift`、`ApplicationImageCache.swift`、`ColorImage.swift`、`About.swift` |

符号表中还能看到 Swift 类名：`Clipboard`、`History`、`HistoryItem`、`HistoryItemContent`、`Storage`、`Search`、`Sorter`、`Popup`、`FloatingPanel`、`PasteStack`、`PinManager`、`KeyChord`、`KeyShortcut`、`NavigationManager`、`Notifier`、`SoftwareUpdater`、`AppDelegate`、`AppState` 等。

> 注意：`nm` 对 Maccy 自身只导出了极少数符号（主体被裁剪）；这些名字来自字符串与 Swift 运行时元数据，无法据此恢复方法实现。

### 3.3 推断的架构

```
MaccyApp (SwiftUI App, LSUIElement)
  └─ AppDelegate / AppState
       ├─ Clipboard (NSPasteboard.general, changeCount 轮询)
       ├─ History / Storage (SwiftData, Storage.sqlite)
       ├─ Search (Fuse 模糊搜索 / regex / exact) + Sorter
       ├─ Popup ↔ FloatingPanel ↔ ContentView / HistoryListView / PreviewItemView
       ├─ PinManager / PasteStack
       ├─ KeyboardShortcuts（Carbon 全局热键）
       ├─ Notifier（UserNotifications + NSSound）
       ├─ ServiceManagement（登录启动）
       ├─ Sparkle（更新）
       ├─ Vision（图片 OCR）
       └─ AppIntents（快捷指令/Siri 实体与动作）
```

---

## 4. 功能证据清单

### 4.1 随包 README（观察；目标内容）

`Contents/Resources/README.md` 明确描述：

- 默认打开快捷键：`⇧⌘C`；`⌘N` 选择、`⌥N` 粘贴、`⌥⇧N` 纯文本粘贴
- `⌥P` 固定/取消固定（固定项获得随机且持久的快捷键）；`⌥⌫` 删除
- `⌘⌫` 清空未固定项；`⇧⌘⌫` 清空全部（含固定项）
- `⌘,` 打开设置；`⌥` 点击菜单栏图标暂停；`⌥⇧` 点击只忽略下一次复制
- 默认每 **500 ms** 检查剪贴板；键 `clipboardCheckInterval` 可改（示例 `0.1`）
- 默认忽略类型：`org.nspasteboard.TransientType`、`org.nspasteboard.ConcealedType`、`org.nspasteboard.AutoGeneratedType` 始终忽略；另有默认列表 `com.agilebits.onepassword`、`com.typeit4me.clipping`、`de.petermaurer.TransientPasteboardType`、`Pasteboard generator type`、`net.antelle.keeweb`
- 忽略 Universal Clipboard 可添加 `com.apple.is-remote-clipboard`
- 自动粘贴需要辅助功能（Accessibility）权限
- 设置键示例：`defaults write org.p0deje.Maccy ignoreEvents true`、`showFooter 1`

### 4.2 本地化字符串（观察；`en.lproj`）

- **General**：Search 模式 `Fuzzy` / `Exact` / `Mixed` / `Regular expressions`；`Paste automatically`；`Paste without formatting`；`Launch at login`；`Show preview`（默认 `⌃Space`）；`Open` / `Pin` / `Delete` 快捷键；`Notifications and sounds`
- **Appearance**：`Show footer`、`Show menu icon`、`Show search field`（Always / During search）、`Show title before search field`、`Show application icons`、`Show special symbols`、`Show hex color swatch`、`Show recent copy next to menu icon`、`Pin to`（Top / Bottom）、`Popup at`（Cursor / Menu icon / Screen center / Window center / Last position）、`Image height`（默认 40）、`Preview delay`（默认 1500 ms）、`Open Preview automatically`、`Highlight matches`（Bold / Italic / Underline / Color）
- **Storage**：保存类型 `Text` / `Images` / `Files`；`Size`（默认 200 项）；`Sort by`（Time of last copy / Time of first copy / Number of copies 等）；当前磁盘占用
- **Pins**：快捷键、标题、内容可自定义；仅纯文本可编辑；富文本编辑会丢失格式
- **Ignore**：Applications、Pasteboard types、Regular expressions 三个标签页；`Ignore all applications except listed`
- **Advanced**：`Clear history on quit`、`Clear system clipboard too`、`Turn off` / `ignoreEvents` / `ignoreOnlyNextEvent` 说明
- **Preview**：`Copy extracted text.`、`Dimensions:`、`Size:`、`First copy time:`、`Last copy time:`、`Number of copies:`、`Application:`
- **Localizable**：`clear` / `clear_all` / `preferences` / `quit` / `about` / `type to search…` / 清空确认对话框 / 固定状态辅助功能文本

### 4.3 二进制字符串（观察）

偏好/模型相关标识符（节选）：

- 存储与模型：`Storage.sqlite`、`HistoryItem`、`HistoryItemContent`、`firstCopiedAt`、`lastCopiedAt`、`numberOfCopies`、`pinned`、`pinOrder`、`storage`、`storageMode`、`sortBy`、`size`、`pasteStack`、`pasteStackId`
- 外观：`showFooter`、`showSearch`、`showTitle`、`showInStatusBar`、`showRecentCopyInMenuBar`、`searchVisibility`、`searchMode`、`popupAt`、`pinTo`、`imageHeight`、`previewDelay`、`showSpecialSymbols`、`showApplicationIcons`、`showHexColorSwatch`、`openPreviewAutomatically`、`highlightMatch*`
- 行为：`pasteAutomatically`、`pasteWithoutFormatting`、`launchAtLogin`、`clearOnQuit`、`clearSystemClipboard`、`open` / `pin` / `delete`（快捷键）、`ignoreEvents`、`ignoreOnlyNextEvent`、`ignoredTypes` / `enabledPasteboardTypes`、`ignoredApps`、`ignoredRegexps`、`ignoreAllAppsExceptListed`、`checkForUpdates`
- 粘贴板：`generalPasteboard`、`changeCount` 语义（`checkForChangesInPasteboard`）、`pasteboardItems`、`clearContents`、`NSPasteboardWriting`、`writableTypesForPasteboard:`、`org.nspasteboard.source`、`org.nspasteboard.ConcealedType`、`org.nspasteboard.TransientType`、`org.nspasteboard.AutoGeneratedType`、`com.apple.is-remote-clipboard`、`Apple Web Archive pasteboard type`、`com.apple.WebKit.custom-pasteboard-data`
- 快捷键/输入：`KeyChord`、`KeyShortcut`、`KeyboardLayout`、`ModifierFlags`、`forwardDelete`、`keypadClear`
- 通知/声音：`Notifier`、`NSSound`、`notificationCenter`、`soundSetting`
- App Intents：`HistoryItemAppEntity`、`Item in Clipboard History`、`Item from Clipboard History`、`Get Item from Clipboard History`、`Delete Item from Clipboard History`、`Clear Clipboard History`、`Select Item in Clipboard History`
- 登录启动错误：`Failed to %s launch at login: %s`

### 4.4 2.8.0 更新说明（观察；随包 `appcast.xml`）

- 新增 VoiceOver 辅助功能
- 新增固定项拖拽重排
- 在预览中直接编辑固定项（移除 Pins 设置面板）
- 固定项快捷键支持特殊符号 `[];'./-=\`
- 图片预览显示尺寸
- 支持忽略 `/Applications` 之外的 app
- **改进 OCR 准确率并自动检测语言**
- 不再保存 Safari Web Archive 及未选中的粘贴板类型
- 修复历史项内存泄漏、菜单栏标题渲染缓慢、孤立内容残留、U+FFFC 导致 macOS 26 卡死、隐藏 footer 提示换行、设置窗口过窄
- 迁移到 Swift 6

### 4.5 未知（unknown）

- 各函数的具体实现、边界条件与并发模型（无伪代码）
- `Storage.sqlite` 的精确表结构/关系（仅有模型名与字段名）
- 每个 UserDefaults 键的精确默认值与类型
- Fuse 模糊搜索的具体参数与打分策略
- OCR 请求配置（识别语言、候选数）与“Copy extracted text”触发细节
- 忽略 app 的识别方式（bundle id 还是进程名）与粘贴板类型优先级
- Sparkle 更新渠道、签名与 App Store Review 逻辑

---

## 5. Pastey 的实现映射

Pastey 采用 **Rust 引擎 + SwiftUI 前端** 的混合架构（最初的纯 Rust AppKit 自绘 UI 已按需求替换为 SwiftUI），不包含 Maccy 的源代码；以下为行为对齐情况。

- **Rust 引擎**（`engine/`，独立进程 `pastey-engine`）：剪贴板监控（NSPasteboard）、SQLite 历史、去重/固定/裁剪、搜索排序、忽略规则、配置持久化；通过 stdin/stdout 的逐行 JSON 协议与前端通信。
- **SwiftUI 前端**（`ui/Sources/PasteyUI/`，主进程 `Pastey`）：悬浮毛玻璃面板、列表/预览/设置窗口、菜单栏状态项、Carbon 全局热键、权限与截图触发、自动粘贴注入。

| Maccy 能力（证据来源） | Pastey 状态 | 实现位置 |
| --- | --- | --- |
| 菜单栏应用、无 Dock 图标 | ✅ | `Info.plist`（`LSUIElement`）+ Swift `NSApplication.setActivationPolicy(.accessory)` + `NSStatusItem`（`StatusBarController.swift`） |
| 粘贴板轮询、changeCount 去重 | ✅ | `engine/src/main.rs::Engine::poll`（60 ms 轮询循环，仅在 changeCount 变化时读取）；`engine/src/clipboard.rs` |
| 文本 / RTF / HTML / PNG / TIFF / 文件 URL | ✅ | `engine/src/clipboard.rs::read_clipboard` / `write_item` |
| 去重、复制计数、最近复制时间 | ✅ | `engine/src/store.rs::upsert` |
| 模糊 / 精确 / 正则搜索 | ✅ | `engine/src/search.rs`（自实现模糊子序列打分 + `regex` crate） |
| 固定置顶/置底、排序方式 | ✅ | `engine/src/search.rs::visible_indices`、`engine/src/config.rs` |
| 忽略粘贴板类型、应用、正则 | ✅ | `engine/src/clipboard.rs`、`config.json` |
| 忽略下一次 / 暂停监控（含 ⌥ 点击图标） | ✅ | `AppModel.swift`（`togglePause` / `ignoreNext`）、`StatusBarController.swift` |
| 打开/粘贴/纯文本粘贴/固定/删除/清空快捷键 | ✅ | `AppModel.swift::handleKey` + `PanelController.swift` 本地事件监听 |
| 弹出位置、图片高度、十六进制色块、特殊符号、应用图标、footer、搜索框显示策略 | ✅ | `engine/src/config.rs` 持久化，`Views.swift` / `SettingsView.swift` 渲染 |
| 预览面板（⌃Space） | ✅（自适应文本、图片、文件列表、统计卡片） | `Views.swift`（`PreviewView`） |
| 设置面板（通用/外观/存储/忽略/高级） | ✅（SwiftUI 原生 Form 风格独立窗口，实时保存到 JSON） | `SettingsView.swift`、`AppModel.swift` |
| 登录启动 | ✅（`SMAppService.mainApp`） | `SystemHelpers.swift`（`LoginItem`） |
| Sparkle 自动更新 | ❌ 未实现 | — |
| 粘贴栈（Paste Stack） | ❌ 未实现 | — |
| 固定项拖拽重排、预览内编辑固定项 | ❌ 未实现（可在 `config.json`/后续版本扩展） | — |
| 图片 OCR / “Copy extracted text” | ❌ 未实现（Maccy 使用 Vision；Pastey 已打通截图流程，可在后续接入 Vision） | — |
| App Intents / 快捷指令 / Siri | ❌ 未实现 | — |
| VoiceOver 辅助功能 | ⚠️ 部分（原生 SwiftUI 控件提供基础辅助功能；列表行与自定义按钮尚未逐项标注） | — |
| 通知中心通知 | ❌ 未实现（菜单栏/底部状态条短暂提示 + 可选提示音） | — |
| **截图（新增）** | ✅ 区域 / 窗口 / 全屏截图 → 临时 PNG → 编辑器 | `AppModel.swift::requestScreenshot`、`SystemHelpers.swift`（`ScreenshotLauncher`） |
| **截图编辑器（新增，仿微信）** | ✅ 矩形 / 椭圆 / 箭头 / 画笔 / 马赛克 / 文字、8 色、3 档粗细/字号、撤销、保存、贴图、取消、完成 | `ScreenshotEditorModel.swift`、`ScreenshotEditorCanvas.swift`、`ScreenshotEditorView.swift`、`ScreenshotEditorManager.swift` |
| **贴图 / 钉在最顶层（新增）** | ✅ `statusBar` 层级置顶窗口，可拖动、滚轮缩放、右键复制/保存/取消固定；预览图片也可钉在桌面 | `PinWindowManager.swift`、`Views.swift`（PreviewHeader） |

### 5.1 截图功能设计（Pastey 新增）

1. 触发入口：
   - 全局快捷键 `⌃⇧⌘S`（`config.screenshot_hotkey` 可改）
   - 菜单栏右键菜单：`Capture Region / Capture Window / Capture Full Screen`
   - 弹出面板底部右侧 `⌃⇧⌘S 截图` 可点击；面板内 `⌘⇧S`
2. 权限：SwiftUI 主进程首次调用 `CGPreflightScreenCaptureAccess()` / `CGRequestScreenCaptureAccess()`；未授权时自动打开“系统设置 → 隐私与安全性 → 屏幕录制”，并在菜单栏/底部状态条提示 `请开启屏幕录制权限`。
3. 采集：由 Swift 主进程调用系统 `/usr/sbin/screencapture`（保证 TCC 归属 Pastey.app），同时 Rust 引擎预先 `arm_screenshot`：
   - 区域：`-i -c -x -t png`（`-i` 交互选择，空格切换窗口模式）
   - 窗口：`-i -c -W -x -t png`
   - 全屏：`-c -x -t png`
4. 编辑器（仿微信）：截图先保存为临时 PNG（`screencapture` 不再带 `-c`），随后由 SwiftUI 深色圆角编辑器加载；支持矩形、椭圆、箭头、画笔、马赛克（CoreImage `CIPixellate`）、文字（画布内行内 `NSTextField` 输入）、8 色调色板、3 档粗细/字号（同时决定文字 16/20/26pt）、撤销、保存（`NSSavePanel`）、贴图、取消、完成。标注以图片像素坐标存储，显示（AppKit 画布）与导出（CoreGraphics + CoreText）分离，导出保持原图分辨率。
5. 入库：只有点击「完成」或「贴图」时才 `arm_screenshot`（arm 响应返回 pending 状态）并把编辑后的 PNG + TIFF 写入粘贴板；引擎检测到图片变化后置 `is_screenshot = true`、来源 `Screenshot`，写入 SQLite、推送 `state` 与 `screenshot_saved`。取消或仅保存文件不会改动剪贴板/历史；取消时删除临时文件。引擎保留 `cancel_screenshot` 与 180 秒超时兜底。
6. 贴图：渲染最终图片后创建无边框、不抢焦点、`statusBar` 层级（25）的 `PinnedImagePanel`，`canJoinAllSpaces + fullScreenAuxiliary`，显示在所有普通/浮动窗口之上；支持拖动（`performDrag`）、滚轮缩放（0.2×–4×）、悬停关闭按钮、右键复制图片 / 保存为 PNG / 取消固定。贴图同时执行「完成」入库流程，因此也保存在历史中；预览页对图片条目提供「钉在桌面」按钮。
7. 展示：列表显示圆角缩略图（叠加相机徽标）、`截图 · 宽×高`、文件大小；预览面板按比例适配显示；重新复制时同时写入 `public.png` 与 `public.tiff`，兼容只接受 TIFF 的旧应用。

---

## 6. 复现方式

```bash
# 在已安装 rea 的环境中重新导出证据包（需重新 open_binary）：见 docs/rea-evidence.json

# 快速复核二进制中的关键字符串（同一 SHA-256）
shasum -a 256 /Applications/Maccy.app/Contents/MacOS/Maccy
strings -a /Applications/Maccy.app/Contents/MacOS/Maccy | grep -E '^Maccy/.*\.swift$' | sort -u | wc -l   # 78
strings -a /Applications/Maccy.app/Contents/MacOS/Maccy | grep -E 'Storage\.sqlite|org\.nspasteboard\.|clipboardCheckInterval'
plutil -p /Applications/Maccy.app/Contents/Info.plist | head -40
```
