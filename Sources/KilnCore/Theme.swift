import Foundation

public struct Style {
    public var fg: UInt32?
    public var bg: UInt32?
    public var italic = false
    public var bold = false
}

/// A TextMate/Sublime `.tmTheme` color scheme. Colors are 0xRRGGBBAA.
public final class ColorScheme {
    public var name = "Monokai"
    public var background: UInt32 = 0x272822FF
    public var foreground: UInt32 = 0xF8F8F2FF
    public var caret: UInt32 = 0xF8F8F0FF
    public var selection: UInt32 = 0x49483EFF
    public var lineHighlight: UInt32 = 0x3E3D32FF
    public var findHighlight: UInt32 = 0xFFE792FF
    public var bracketsForeground: UInt32 = 0xF8F8F2A5
    private var rules: [(selector: String, style: Style)] = []
    private var kindStyles: [Style] = []

    public var isDark: Bool {
        let r = Double((background >> 24) & 0xFF), g = Double((background >> 16) & 0xFF), b = Double((background >> 8) & 0xFF)
        return 0.299 * r + 0.587 * g + 0.114 * b < 128
    }

    public static func parseHex(_ s: String) -> UInt32? {
        var h = s.trimmingCharacters(in: .whitespaces)
        guard h.hasPrefix("#") else { return nil }
        h.removeFirst()
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        if h.count == 6 { h += "FF" }
        guard h.count == 8 else { return nil }
        return UInt32(h, radix: 16)
    }

    private func addRule(_ scope: String, _ fg: String?, _ bg: String? = nil, _ fontStyle: String? = nil) {
        var st = Style()
        st.fg = fg.flatMap(Self.parseHex)
        st.bg = bg.flatMap(Self.parseHex)
        st.italic = fontStyle?.contains("italic") ?? false
        st.bold = fontStyle?.contains("bold") ?? false
        for part in scope.split(separator: ",") {
            // Drop exclusions ("a - b") and keep the innermost scope of descendant selectors.
            let positive = part.components(separatedBy: " - ")[0].trimmingCharacters(in: .whitespaces)
            guard let last = positive.split(separator: " ").last, !last.contains("|"), !last.contains("(") else { continue }
            rules.append((String(last), st))
        }
    }

    /// Built-in Monokai, used when no scheme file is configured.
    public static func monokai() -> ColorScheme {
        let c = ColorScheme()
        let table: [(String, String?, String?)] = [
            ("comment", "#75715E", nil), ("string", "#E6DB74", nil),
            ("constant.numeric", "#AE81FF", nil), ("constant.language", "#AE81FF", nil),
            ("constant.character, constant.other", "#AE81FF", nil),
            ("keyword", "#F92672", nil), ("storage", "#F92672", nil), ("storage.type", "#66D9EF", "italic"),
            ("entity.name", "#A6E22E", nil), ("variable.parameter", "#FD971F", "italic"),
            ("variable.language", "#FD971F", "italic"), ("entity.name.tag", "#F92672", nil),
            ("entity.other.attribute-name", "#A6E22E", nil), ("variable.function", "#66D9EF", nil),
            ("support.function", "#66D9EF", nil), ("support.constant", "#66D9EF", nil),
            ("support.type, support.class", "#66D9EF", "italic"),
            ("meta.structure.dictionary.json string.quoted.double.json", "#CFCFC2", nil),
            ("string.unquoted.yaml", "#F8F8F2", nil), ("meta.diff, meta.diff.header", "#75715E", nil),
            ("markup.deleted", "#F92672", nil), ("markup.inserted", "#A6E22E", nil), ("markup.changed", "#E6DB74", nil),
        ]
        for (s, fg, fs) in table { c.addRule(s, fg, nil, fs) }
        c.buildKinds()
        return c
    }

    public static func load(path: String) -> ColorScheme? {
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let settings = plist["settings"] as? [[String: Any]] else { return nil }
        let c = ColorScheme()
        c.name = plist["name"] as? String ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        for entry in settings {
            guard let s = entry["settings"] as? [String: Any] else { continue }
            func hex(_ k: String) -> UInt32? { (s[k] as? String).flatMap(parseHex) }
            if let scope = entry["scope"] as? String {
                c.addRule(scope, s["foreground"] as? String, s["background"] as? String, s["fontStyle"] as? String)
            } else {
                c.background = hex("background") ?? c.background
                c.foreground = hex("foreground") ?? c.foreground
                c.caret = hex("caret") ?? c.caret
                c.selection = hex("selection") ?? c.selection
                c.lineHighlight = hex("lineHighlight") ?? c.lineHighlight
                c.findHighlight = hex("findHighlight") ?? c.findHighlight
                c.bracketsForeground = hex("bracketsForeground") ?? c.bracketsForeground
            }
        }
        c.buildKinds()
        return c
    }

    /// Longest-prefix match of a scope name against the scheme's selectors.
    public func style(scope: String) -> Style? {
        var best: Style? = nil
        var bestLen = -1
        for (sel, st) in rules where sel.count >= bestLen {
            if scope == sel || scope.hasPrefix(sel + ".") { best = st; bestLen = sel.count }
        }
        return best
    }

    private static func scopes(_ k: TokenKind) -> [String] {
        switch k {
        case .comment: return ["comment.line"]
        case .string: return ["string.quoted"]
        case .number: return ["constant.numeric"]
        case .constant: return ["constant.language"]
        case .keyword: return ["keyword.control"]
        case .op: return ["keyword.operator"]
        case .storage: return ["storage.type"]
        case .type: return ["support.class"]
        case .call: return ["variable.function", "support.function"]
        case .name: return ["entity.name.function"]
        case .tag, .key: return ["entity.name.tag"]
        case .attribute: return ["entity.other.attribute-name"]
        case .variable: return ["variable.parameter"]
        case .selfVar: return ["variable.language"]
        case .jsonKey: return ["string.quoted.double.json", "string"]
        case .plainScalar: return ["string.unquoted.yaml", "string"]
        case .heading: return ["entity.name.section", "keyword"]
        case .inserted: return ["markup.inserted"]
        case .deleted: return ["markup.deleted"]
        case .changed: return ["markup.changed"]
        case .meta: return ["meta.diff.header"]
        }
    }

    private func buildKinds() {
        kindStyles = TokenKind.allCases.map { k in
            for s in Self.scopes(k) { if let st = style(scope: s) { return st } }
            return Style()
        }
    }

    public func style(_ k: TokenKind) -> Style { kindStyles[Int(k.rawValue)] }
}
