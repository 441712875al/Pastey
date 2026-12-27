import AppKit
import SwiftUI

final class PasteyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Owns the floating SwiftUI popup panel, positions it, handles focus loss and
/// hosts the regular Preferences window.
final class PanelController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let panel: PasteyPanel
    private let hostingView: NSHostingView<AnyView>
    private var settingsWindow: NSWindow?
    private var keyMonitor: Any?
    private var prevApp: NSRunningApplication?
    private var topLeft: NSPoint?
    private var lastPosition: NSPoint?
    private var appliedAppearance: Appearance?
    weak var statusController: StatusBarController?

    init(model: AppModel) {
        self.model = model
        let panel = PasteyPanel(
            contentRect: NSRect(x: 0, y: 0, width: Metrics.width, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow

        let hosting = NSHostingView(rootView: AnyView(RootView().environmentObject(model)))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.cornerRadius = Metrics.panelRadius
        hosting.layer?.masksToBounds = true
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
        self.hostingView = hosting
        super.init()
        panel.delegate = self

        model.onTogglePopup = { [weak self] in self?.togglePopup() }
        model.onHidePanel = { [weak self] reactivate in self?.hide(reactivatePrevious: reactivate) }
        model.onOpenSettings = { [weak self] in self?.openSettings() }
        model.onLayoutChange = { [weak self] in self?.layoutChanged() }
        model.onStatusChange = { [weak self] in
            self?.refreshAppearance()
            self?.refreshSettingsTitle()
            self?.statusController?.update()
        }
        model.onQuit = { NSApp.terminate(nil) }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.panel.isVisible, self.panel.isKeyWindow else { return event }
            return self.model.handleKey(event) ? nil : event
        }
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    // MARK: Show / hide

    func togglePopup() {
        if panel.isVisible {
            hide(reactivatePrevious: true)
        } else {
            showPopup()
        }
    }

    func showPopup() {
        guard !model.captureInProgress else { return }
        if panel.isVisible {
            model.prepareForShow()
            model.focusTick += 1
            return
        }
        capturePreviousApp()
        model.prepareForShow()
        computeTopLeft()
        applyFrame()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeFirstResponder(hostingView)
        model.focusTick += 1
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.panel.makeFirstResponder(self.hostingView)
            self.model.focusTick += 1
            if ProcessInfo.processInfo.environment["PASTEY_DEBUG_FOCUS"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    guard let self else { return }
                    let responder = String(describing: self.panel.firstResponder)
                    let line = "DEBUG focus key=\(self.panel.isKeyWindow) active=\(NSApp.isActive) responder=\(responder)\n"
                    FileHandle.standardError.write(Data(line.utf8))
                }
            }
        }
    }

    func hide(reactivatePrevious: Bool) {
        guard panel.isVisible || model.panelVisible else {
            if reactivatePrevious { activatePreviousApp() }
            return
        }
        if let topLeft { lastPosition = topLeft }
        panel.orderOut(nil)
        model.panelDidHide()
        if reactivatePrevious {
            activatePreviousApp()
        } else {
            prevApp = nil
        }
    }

    func appResignedActive() {
        if panel.isVisible {
            hide(reactivatePrevious: false)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        if panel.isVisible {
            hide(reactivatePrevious: false)
        }
    }

    private func capturePreviousApp() {
        let pid = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != pid {
            prevApp = front
        }
    }

    private func activatePreviousApp() {
        if let app = prevApp {
            app.activate(options: [.activateAllWindows])
        }
        prevApp = nil
    }

    // MARK: Layout

    func layoutChanged() {
        guard panel.isVisible else { return }
        applyFrame()
    }

    private func applyFrame() {
        guard let anchor = topLeft else { return }
        let width = Metrics.width
        let height = max(120, model.panelHeight)
        let clamped = clampTopLeft(anchor, width: width, height: height)
        topLeft = clamped
        let frame = NSRect(x: clamped.x, y: clamped.y - height, width: width, height: height)
        panel.setFrame(frame, display: true)
        hostingView.frame = NSRect(origin: .zero, size: frame.size)
        panel.invalidateShadow()
    }

    private func visibleFrame(for point: NSPoint) -> NSRect {
        for screen in NSScreen.screens where screen.frame.contains(point) {
            return screen.visibleFrame
        }
        return NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 25, width: 1440, height: 875)
    }

    private func clampTopLeft(_ point: NSPoint, width: CGFloat, height: CGFloat) -> NSPoint {
        let probe = NSPoint(x: point.x + width / 2, y: point.y - height / 2)
        let vf = visibleFrame(for: probe)
        let margin: CGFloat = 8
        let minX = vf.minX + margin
        let maxX = vf.maxX - width - margin
        let x = maxX < minX ? vf.maxX - width : min(max(point.x, minX), maxX)
        let maxTop = vf.maxY - margin
        let minTop = vf.minY + height + margin
        let y = minTop > maxTop ? maxTop : min(max(point.y, minTop), maxTop)
        return NSPoint(x: x, y: y)
    }

    private func computeTopLeft() {
        let width = Metrics.width
        let height = max(120, model.panelHeight)
        let mouse = NSEvent.mouseLocation
        let candidate: NSPoint
        switch model.config.popupAt {
        case .cursor:
            candidate = NSPoint(x: mouse.x - width / 2, y: mouse.y - 12)
        case .screenCenter:
            let vf = visibleFrame(for: mouse)
            candidate = NSPoint(x: vf.midX - width / 2, y: vf.midY + height / 2)
        case .menuIcon:
            if let frame = statusController?.buttonFrameInScreen {
                candidate = NSPoint(x: frame.midX - width / 2, y: frame.minY - 4)
            } else {
                candidate = NSPoint(x: mouse.x - width / 2, y: mouse.y - 12)
            }
        case .lastPosition:
            if let last = lastPosition {
                candidate = last
            } else {
                candidate = NSPoint(x: mouse.x - width / 2, y: mouse.y - 12)
            }
        }
        topLeft = clampTopLeft(candidate, width: width, height: height)
    }

    // MARK: Settings window

    func openSettings() {
        if panel.isVisible {
            hide(reactivatePrevious: false)
        }
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: SettingsView.size),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            let content = NSHostingView(rootView: SettingsView().environmentObject(model))
            content.sizingOptions = []
            content.safeAreaRegions = []
            window.contentView = content
            window.center()
            window.setFrameAutosaveName("PasteySettingsWindow")
            // The content extends under the title bar, so size the whole window.
            var frame = window.frame
            frame.origin.y = frame.maxY - SettingsView.size.height
            frame.size = SettingsView.size
            window.setFrame(frame, display: false)
            settingsWindow = window
        }
        refreshSettingsTitle()
        model.settingsOpen = true
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func refreshAppearance() {
        let override = ProcessInfo.processInfo.environment["PASTEY_FORCE_APPEARANCE"]
        let appearance = override.flatMap(Appearance.init(rawValue:)) ?? model.config.appearance
        guard appliedAppearance != appearance else { return }
        NSApp.appearance = appearance.appKitAppearance
        appliedAppearance = appearance
    }

    private func refreshSettingsTitle() {
        settingsWindow?.title = model.t("Pastey Settings", "Pastey 设置")
    }

    // MARK: Dev / test helpers

    var panelView: NSView { panel.contentView ?? hostingView }
    var settingsContentView: NSView? { settingsWindow?.contentView }
    var isSettingsVisible: Bool { settingsWindow?.isVisible ?? false }
    var isPanelVisible: Bool { panel.isVisible }
    var popupFrame: NSRect { panel.frame }
    var popupWindowLevel: Int { panel.level.rawValue }
}
