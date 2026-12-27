import AppKit
import Carbon.HIToolbox

enum ShortcutAction: String, Identifiable, CaseIterable {
    case history, screenshot

    var id: Self { self }

    var keyPath: WritableKeyPath<Config, String> {
        switch self {
        case .history: return \.openHotkey
        case .screenshot: return \.screenshotHotkey
        }
    }
}

struct Shortcut: Hashable {
    let keyCode: UInt32
    let modifiers: UInt32

    private static let flags: [(String, UInt32, NSEvent.ModifierFlags, String)] = [
        ("ctrl", UInt32(controlKey), .control, "⌃"),
        ("alt", UInt32(optionKey), .option, "⌥"),
        ("shift", UInt32(shiftKey), .shift, "⇧"),
        ("cmd", UInt32(cmdKey), .command, "⌘"),
    ]

    init?(_ combo: String) {
        var modifiers: UInt32 = 0
        var keyCode: UInt32?
        for raw in combo.lowercased().split(separator: "+", omittingEmptySubsequences: false) {
            switch raw.trimmingCharacters(in: .whitespaces) {
            case "ctrl", "control": modifiers |= UInt32(controlKey)
            case "alt", "option", "opt": modifiers |= UInt32(optionKey)
            case "shift": modifiers |= UInt32(shiftKey)
            case "cmd", "command", "meta", "super": modifiers |= UInt32(cmdKey)
            case let key:
                guard keyCode == nil, let code = Self.keyCodes[key] else { return nil }
                keyCode = code
            }
        }
        guard let keyCode, modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 else { return nil }
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        let code = UInt32(event.keyCode)
        let modifiers = Self.flags.reduce(UInt32(0)) { mask, flag in
            event.modifierFlags.contains(flag.2) ? mask | flag.1 : mask
        }
        guard Self.keyNames[code] != nil, modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 else {
            return nil
        }
        self.keyCode = code
        self.modifiers = modifiers
    }

    var serialized: String {
        (Self.flags.filter { modifiers & $0.1 != 0 }.map { $0.0 } + [Self.keyNames[keyCode] ?? ""]).joined(separator: "+")
    }

    var label: String {
        let key = Self.keyNames[keyCode] ?? ""
        return Self.flags.filter { modifiers & $0.1 != 0 }.map { $0.3 }.joined()
            + keyLabel(key)
    }

    // Use the active keyboard layout for display. The saved token identifies a
    // physical key, so it can still be loaded after switching input sources.
    private func keyLabel(_ key: String) -> String {
        if key.count > 1 {
            return ["space": "Space", "up": "↑", "down": "↓", "left": "←", "right": "→"][key]
                ?? key.uppercased()
        }
        let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return key.uppercased()
        }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return key.uppercased() }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(
            layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, characters.count, &length, &characters
        )
        return status == noErr && length > 0
            ? String(decoding: characters.prefix(length), as: UTF16.self).uppercased()
            : key.uppercased()
    }

    private static let keyNames = Dictionary(uniqueKeysWithValues: keyCodes.map { ($0.value, $0.key) })
    private static let keyCodes: [String: UInt32] = [
        "a": UInt32(kVK_ANSI_A), "s": UInt32(kVK_ANSI_S), "d": UInt32(kVK_ANSI_D),
        "f": UInt32(kVK_ANSI_F), "h": UInt32(kVK_ANSI_H), "g": UInt32(kVK_ANSI_G),
        "z": UInt32(kVK_ANSI_Z), "x": UInt32(kVK_ANSI_X), "c": UInt32(kVK_ANSI_C),
        "v": UInt32(kVK_ANSI_V), "b": UInt32(kVK_ANSI_B), "q": UInt32(kVK_ANSI_Q),
        "w": UInt32(kVK_ANSI_W), "e": UInt32(kVK_ANSI_E), "r": UInt32(kVK_ANSI_R),
        "y": UInt32(kVK_ANSI_Y), "t": UInt32(kVK_ANSI_T),
        "1": UInt32(kVK_ANSI_1), "2": UInt32(kVK_ANSI_2), "3": UInt32(kVK_ANSI_3),
        "4": UInt32(kVK_ANSI_4), "5": UInt32(kVK_ANSI_5), "6": UInt32(kVK_ANSI_6),
        "7": UInt32(kVK_ANSI_7), "8": UInt32(kVK_ANSI_8), "9": UInt32(kVK_ANSI_9),
        "0": UInt32(kVK_ANSI_0),
        "o": UInt32(kVK_ANSI_O), "u": UInt32(kVK_ANSI_U), "i": UInt32(kVK_ANSI_I),
        "p": UInt32(kVK_ANSI_P), "l": UInt32(kVK_ANSI_L), "j": UInt32(kVK_ANSI_J),
        "k": UInt32(kVK_ANSI_K), "n": UInt32(kVK_ANSI_N), "m": UInt32(kVK_ANSI_M),
        "space": UInt32(kVK_Space), ",": UInt32(kVK_ANSI_Comma), ".": UInt32(kVK_ANSI_Period),
        "/": UInt32(kVK_ANSI_Slash), "[": UInt32(kVK_ANSI_LeftBracket),
        "]": UInt32(kVK_ANSI_RightBracket), "\\": UInt32(kVK_ANSI_Backslash),
        "-": UInt32(kVK_ANSI_Minus), "=": UInt32(kVK_ANSI_Equal), "`": UInt32(kVK_ANSI_Grave),
        ";": UInt32(kVK_ANSI_Semicolon), "'": UInt32(kVK_ANSI_Quote),
        "up": UInt32(kVK_UpArrow), "down": UInt32(kVK_DownArrow),
        "left": UInt32(kVK_LeftArrow), "right": UInt32(kVK_RightArrow),
        "f1": UInt32(kVK_F1), "f2": UInt32(kVK_F2), "f3": UInt32(kVK_F3),
        "f4": UInt32(kVK_F4), "f5": UInt32(kVK_F5), "f6": UInt32(kVK_F6),
        "f7": UInt32(kVK_F7), "f8": UInt32(kVK_F8), "f9": UInt32(kVK_F9),
        "f10": UInt32(kVK_F10), "f11": UInt32(kVK_F11), "f12": UInt32(kVK_F12),
    ]
}

/// Owns Carbon registrations and replaces bindings only after every changed
/// shortcut is available. Existing registrations can be reused when swapping.
final class HotKeyManager {
    enum Failure {
        case invalid, duplicate, unavailable
    }

    private static let signature: OSType = 0x50535459
    private var refs: [Shortcut: EventHotKeyRef] = [:]
    private var keysByID: [UInt32: Shortcut] = [:]
    private var actionsByKey: [Shortcut: ShortcutAction] = [:]
    private var handlerRef: EventHandlerRef?
    private var nextID: UInt32 = 1
    var onAction: ((ShortcutAction, Shortcut) -> Void)?

    init() {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                var identifier = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier
                )
                guard status == noErr, identifier.signature == HotKeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let id = identifier.id
                DispatchQueue.main.async { [weak manager] in
                    guard let manager, let key = manager.keysByID[id],
                          let action = manager.actionsByKey[key] else { return }
                    manager.onAction?(action, key)
                }
                return noErr
            },
            1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handlerRef
        )
    }

    deinit {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    func activeShortcut(for action: ShortcutAction) -> Shortcut? {
        actionsByKey.first { $0.value == action }?.key
    }

    @discardableResult
    func apply(_ config: Config, requiring changed: Set<ShortcutAction> = []) -> Failure? {
        var desired: [Shortcut: ShortcutAction] = [:]
        for action in ShortcutAction.allCases {
            let raw = config[keyPath: action.keyPath]
            guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard let key = Shortcut(raw) else {
                if changed.contains(action) { return .invalid }
                continue
            }
            if let other = desired[key] {
                if changed.contains(action) || changed.contains(other) { return .duplicate }
                continue
            }
            desired[key] = action
        }

        var added: [Shortcut] = []
        for (key, action) in desired where refs[key] == nil {
            if register(key) {
                added.append(key)
            } else if changed.contains(action) {
                for key in added { unregister(key) }
                return .unavailable
            }
        }

        for key in Array(refs.keys) where desired[key] == nil { unregister(key) }
        actionsByKey = desired.filter { refs[$0.key] != nil }
        return nil
    }

    private func register(_ key: Shortcut) -> Bool {
        guard handlerRef != nil else { return false }
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            key.keyCode, key.modifiers, EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref
        )
        guard status == noErr, let ref else { return false }
        refs[key] = ref
        keysByID[id] = key
        return true
    }

    private func unregister(_ key: Shortcut) {
        if let ref = refs.removeValue(forKey: key) { UnregisterEventHotKey(ref) }
        keysByID = keysByID.filter { $0.value != key }
    }
}
