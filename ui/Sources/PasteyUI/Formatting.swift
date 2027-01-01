import AppKit
import SwiftUI

enum UiLang {
    case en
    case zh

    static func resolve(_ setting: Language) -> UiLang {
        switch setting {
        case .en: return .en
        case .zh: return .zh
        case .auto:
            let first = Locale.preferredLanguages.first ?? "en"
            return first.lowercased().hasPrefix("zh") ? .zh : .en
        }
    }
}

func tr(_ lang: UiLang, _ en: String, _ zh: String) -> String {
    lang == .zh ? zh : en
}

func nowMs() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000)
}

func relativeTime(_ thenMs: Int64, _ lang: UiLang, now: Int64 = nowMs()) -> String {
    let delta = max(0, now - thenMs) / 1000
    if lang == .zh {
        switch delta {
        case 0..<5: return "刚刚"
        case 5..<60: return "\(delta) 秒前"
        case 60..<3600: return "\(delta / 60) 分钟前"
        case 3600..<86400: return "\(delta / 3600) 小时前"
        case 86400..<2_592_000: return "\(delta / 86400) 天前"
        default: return "\(delta / 2_592_000) 个月前"
        }
    }
    switch delta {
    case 0..<5: return "just now"
    case 5..<60: return "\(delta)s ago"
    case 60..<3600: return "\(delta / 60)m ago"
    case 3600..<86400: return "\(delta / 3600)h ago"
    case 86400..<2_592_000: return "\(delta / 86400)d ago"
    default: return "\(delta / 2_592_000)mo ago"
    }
}

func humanSize(_ bytes: Int) -> String {
    let units = ["B", "KB", "MB", "GB"]
    var value = Double(bytes)
    var unit = 0
    while value >= 1024 && unit < units.count - 1 {
        value /= 1024
        unit += 1
    }
    return unit == 0 ? "\(bytes) B" : String(format: "%.1f %@", value, units[unit])
}

/// 解析 `#rgb`、`#rgba`、`#rrggbb` 或 `#rrggbbaa` 十六进制颜色值。
func parseHexColor(_ input: String) -> NSColor? {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
    guard !hex.isEmpty, hex.count == 3 || hex.count == 4 || hex.count == 6 || hex.count == 8,
          hex.allSatisfy({ $0.isHexDigit })
    else { return nil }
    let chars = Array(hex)
    func nibble(_ i: Int) -> CGFloat { CGFloat(Int(String(chars[i]), radix: 16) ?? 0) }
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    var a: CGFloat = 1
    switch chars.count {
    case 3:
        r = nibble(0) * 17 / 255; g = nibble(1) * 17 / 255; b = nibble(2) * 17 / 255
    case 4:
        r = nibble(0) * 17 / 255; g = nibble(1) * 17 / 255; b = nibble(2) * 17 / 255
        a = nibble(3) * 17 / 255
    case 6:
        r = (nibble(0) * 16 + nibble(1)) / 255
        g = (nibble(2) * 16 + nibble(3)) / 255
        b = (nibble(4) * 16 + nibble(5)) / 255
    default:
        r = (nibble(0) * 16 + nibble(1)) / 255
        g = (nibble(2) * 16 + nibble(3)) / 255
        b = (nibble(4) * 16 + nibble(5)) / 255
        a = (nibble(6) * 16 + nibble(7)) / 255
    }
    return NSColor(srgbRed: r, green: g, blue: b, alpha: max(a, 0.15))
}

/// 将多行文本折叠为单行预览（支持开启特殊空白字符符号标记），最多处理前 400 个字符以避免长文本渲染卡顿。
func oneLine(_ input: String, special: Bool) -> String {
    let slice = input.count > 400 ? String(input.prefix(400)) : input
    var out = ""
    out.reserveCapacity(min(slice.count, 256))
    let chars = Array(slice)
    var i = 0
    var prevSpace = false
    while i < chars.count {
        let ch = chars[i]
        switch ch {
        case "\r":
            if i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
            out.append(special ? "⏎" : " ")
            prevSpace = false
        case "\n", "\u{2028}", "\u{2029}":
            out.append(special ? "⏎" : " ")
            prevSpace = false
        case "\t":
            out.append(special ? "⇥" : " ")
            prevSpace = false
        case " ":
            if special || !prevSpace { out.append(" ") }
            prevSpace = true
        default:
            if let scalar = ch.unicodeScalars.first, !CharacterSet.controlCharacters.contains(scalar) {
                out.append(ch)
                prevSpace = false
            }
        }
        i += 1
    }
    if special {
        let leading = out.prefix(while: { $0 == " " }).count
        let trailing = out.reversed().prefix(while: { $0 == " " }).count
        if leading > 0 || trailing > 0 {
            let array = Array(out)
            let middle = Array(array.dropFirst(leading).dropLast(trailing))
            out = String(repeating: "␣", count: leading) + String(middle) + String(repeating: "␣", count: trailing)
        }
        return out
    }
    return out.trimmingCharacters(in: .whitespaces)
}

func truncate(_ text: String, _ maxChars: Int) -> String {
    guard text.count > maxChars else { return text }
    guard maxChars > 0 else { return "" }
    return String(text.prefix(maxChars - 1)) + "…"
}

func primaryLine(_ item: EngineItem, special: Bool, lang: UiLang) -> String {
    switch item.kind {
    case "image":
        let label = item.isScreenshot ? tr(lang, "Screenshot", "截图") : tr(lang, "Image", "图片")
        if item.imageWidth > 0 && item.imageHeight > 0 {
            return "\(label) · \(item.imageWidth)×\(item.imageHeight)"
        }
        return label
    case "files":
        let paths = item.filePaths
        guard let first = paths.first else { return tr(lang, "Files", "文件") }
        let name = URL(fileURLWithPath: first).lastPathComponent
        if paths.count > 1 { return "\(name) (+\(paths.count - 1))" }
        return name
    default:
        let line = oneLine(item.text ?? "", special: special)
        return line.isEmpty ? tr(lang, "(empty)", "（空文本）") : line
    }
}

func secondaryLine(_ item: EngineItem, lang: UiLang, showSpecial: Bool) -> String {
    var parts: [String] = []
    parts.append(relativeTime(item.lastCopiedAt, lang))
    if item.copyCount > 1 { parts.append("×\(item.copyCount)") }
    if item.isScreenshot {
        if let app = item.sourceApp, !app.isEmpty, app != "Screenshot" {
            parts.append(app)
        }
    } else if let app = item.sourceApp, !app.isEmpty {
        parts.append(app)
    }
    switch item.kind {
    case "image":
        parts.append(humanSize(item.imageBytes))
    case "files":
        parts.append(tr(lang, "\(item.filePaths.count) files", "\(item.filePaths.count) 个文件"))
    default:
        if showSpecial && item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            parts.append(tr(lang, "whitespace", "空白字符"))
        } else if item.sizeBytes > 0 {
            parts.append(humanSize(item.sizeBytes))
        }
    }
    return parts.joined(separator: " · ")
}

func isURLText(_ item: EngineItem) -> Bool {
    guard item.kind == "text", let text = item.text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
    return text.hasPrefix("http://") || text.hasPrefix("https://")
}

func looksLikeCode(_ text: String) -> Bool {
    let sample = text.count > 300 ? String(text.prefix(300)) : text
    let markers = ["{", "}", ";", "SELECT ", "func ", "def ", "fn ", "const ", "let ", "import ", "=>", " == "]
    return markers.contains(where: { sample.contains($0) })
}

func textSemanticSymbol(_ item: EngineItem) -> String {
    if isURLText(item) { return "link" }
    if let text = item.text, looksLikeCode(text) { return "chevron.left.forwardslash.chevron.right" }
    if item.hasRich { return "doc.richtext" }
    return "doc.plaintext"
}

// MARK: - 应用与文件图标内存缓存（避免滚动时反复查询 LaunchServices 与磁盘）

private enum IconCache {
    static let apps: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 128
        return c
    }()
    static var missingBundles = Set<String>()
    static let files: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 128
        return c
    }()
}

func appIcon(forBundle bundleId: String?) -> NSImage? {
    guard let bundleId, !bundleId.isEmpty else { return nil }
    if IconCache.missingBundles.contains(bundleId) { return nil }
    let key = bundleId as NSString
    if let cached = IconCache.apps.object(forKey: key) { return cached }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
        IconCache.missingBundles.insert(bundleId)
        return nil
    }
    let icon = NSWorkspace.shared.icon(forFile: url.path)
    icon.size = NSSize(width: 32, height: 32)
    IconCache.apps.setObject(icon, forKey: key)
    return icon
}

func fileIcon(for path: String) -> NSImage {
    let key = path as NSString
    if let cached = IconCache.files.object(forKey: key) { return cached }
    let icon = NSWorkspace.shared.icon(forFile: path)
    icon.size = NSSize(width: 36, height: 36)
    IconCache.files.setObject(icon, forKey: key)
    return icon
}
