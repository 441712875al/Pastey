import AppKit
import ApplicationServices
import CoreGraphics
import ServiceManagement
import SwiftUI

/// 原生 AppKit `NSVisualEffectView` 封装，提供纯正 macOS 毛玻璃背景材质。
struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = state
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
        view.state = state
    }
}

enum AppInfo {
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }
    static var icon: NSImage {
        NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName) ?? NSImage(size: .zero)
    }
}

extension Appearance {
    var appKitAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

extension MenuIcon {
    var symbol: String {
        switch self {
        case .pastey: return "square.on.square"
        case .clipboard: return "list.clipboard"
        case .camera: return "viewfinder"
        }
    }
}

struct PasteyLogo: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: AppInfo.icon)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// 统一窗口背景材质：遵循 macOS 系统毛玻璃或纯色窗口背景，无自绘渐变干扰。
struct WindowSurface: View {
    enum Role {
        case popup, settings, editor
    }

    let material: WindowMaterial
    let role: Role
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder var body: some View {
        let translucent = material == .glass && !reduceTransparency
        switch role {
        case .settings:
            Color(nsColor: .windowBackgroundColor)
                .allowsHitTesting(false)
        case .editor:
            if translucent {
                VisualEffectView(material: .hudWindow, blending: .behindWindow, state: .active)
                    .allowsHitTesting(false)
            } else {
                Color(nsColor: .windowBackgroundColor)
                    .allowsHitTesting(false)
            }
        case .popup:
            if translucent {
                VisualEffectView(material: .menu, blending: .behindWindow, state: .active)
                    .allowsHitTesting(false)
            } else {
                Color(nsColor: .windowBackgroundColor)
                    .allowsHitTesting(false)
            }
        }
    }
}

enum Permissions {
    static var accessibilityTrusted: Bool { AXIsProcessTrusted() }
    static var screenRecordingTrusted: Bool { CGPreflightScreenCaptureAccess() }

    static func requestScreenRecording() -> Bool {
        if screenRecordingTrusted { return true }
        return CGRequestScreenCaptureAccess()
    }

    static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

enum CaptureMode: String, Codable, CaseIterable {
    case region, window
    case fullScreen = "full_screen"

    func label(_ lang: UiLang) -> String {
        switch self {
        case .region: return tr(lang, "Region", "区域")
        case .window: return tr(lang, "Window", "窗口")
        case .fullScreen: return tr(lang, "Full screen", "全屏")
        }
    }

    var arguments: [String] {
        switch self {
        case .region:
            return ["-i", "-x", "-t", "png"]
        case .window:
            return ["-i", "-W", "-x", "-t", "png"]
        case .fullScreen:
            return ["-x", "-t", "png"]
        }
    }
}

enum ScreenshotLauncher {
    static func makeTempURL() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PasteyCapture", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("capture-\(UUID().uuidString).png")
    }

    /// 调用系统 `screencapture` 写入临时 PNG 文件，供编辑器标注或直接入库。
    static func launch(_ mode: CaptureMode, to url: URL, onExit: @escaping (Process) -> Void) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = mode.arguments + [url.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = onExit
        do {
            try process.run()
            return true
        } catch {
            NSLog("Pastey: screencapture failed to launch: %@", String(describing: error))
            return false
        }
    }
}

enum PasteHelper {
    private static let eventQueue = DispatchQueue(label: "dev.pastey.paste", qos: .userInteractive)

    /// 探测前序目标应用完成焦点恢复后立即投递 `⌘V`，消除固定长等待与主线程休眠阻塞。
    static func pasteWhenReady(targetPID: pid_t?, attempt: Int = 0) {
        let ready: Bool
        if let targetPID {
            ready = NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID
        } else {
            ready = attempt >= 2
        }
        if ready || attempt >= 8 {
            sendCmdV()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) {
            pasteWhenReady(targetPID: targetPID, attempt: attempt + 1)
        }
    }

    /// 在后台高优先级队列合成 `⌘V` 键盘事件（需要辅助功能权限）。
    static func sendCmdV() {
        eventQueue.async {
            guard let source = CGEventSource(stateID: .hidSystemState) else { return }
            let down = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
            down?.flags = .maskCommand
            up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap)
            eventQueue.asyncAfter(deadline: .now() + 0.008) {
                up?.post(tap: .cghidEventTap)
            }
        }
    }
}

enum LoginItem {
    static func set(_ enabled: Bool) -> Result<Void, Error> {
        let service = SMAppService.mainApp
        do {
            if enabled {
                try service.register()
            } else {
                if service.status == .notRegistered { return .success(()) }
                try service.unregister()
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}

enum SystemOpen {
    static func path(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    static func configFile(_ path: String) {
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: Data("{}".utf8))
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
}

enum Haptics {
    static func playCopySound() {
        NSSound(named: NSSound.Name("Tink"))?.play()
    }
}

enum DebugDump {
    /// 将 NSView 离屏渲染为 PNG 快照（用于 `PASTEY_DUMP_UI` 视觉回归检查）。
    static func dump(view: NSView, to path: String) {
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }
        if let rep = view.bitmapImageRepForCachingDisplay(in: bounds) {
            view.cacheDisplay(in: bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: path))
                return
            }
        }
        guard let layer = view.layer, let ctx = CGContext(
            data: nil,
            width: Int(bounds.width * 2),
            height: Int(bounds.height * 2),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        ctx.scaleBy(x: 2, y: 2)
        layer.render(in: ctx)
        if let image = ctx.makeImage() {
            let rep = NSBitmapImageRep(cgImage: image)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
    }
}
