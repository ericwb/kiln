import Foundation

/// User preferences, stored as JSON with Sublime Text-compatible key names.
public final class Settings {
    public static let defaults: [String: Any] = [
        "font_face": "Menlo",
        "font_size": 12,
        "color_scheme": "",
        "theme": "auto",
        "draw_white_space": "selection",
        "rulers": [Int](),
        "tab_size": 4,
        "translate_tabs_to_spaces": false,
        "detect_indentation": true,
        "auto_indent": true,
        "auto_match_enabled": true,
        "trim_trailing_white_space_on_save": "none",
        "ensure_newline_at_eof_on_save": false,
        "show_full_path": true,
        "highlight_line": false,
        "line_numbers": true,
        "scroll_past_end": true,
        "hot_exit": true,
        "file_extensions": [String: String](),
        "folder_exclude_patterns": [".git", ".svn", ".hg", "node_modules", "__pycache__", ".build", "target", ".venv", ".tox", ".mypy_cache", ".pytest_cache", "DerivedData"],
        "file_exclude_patterns": [".DS_Store", "*.pyc", "*.o", "*.a", "*.dylib", "*.so", "*.class", "*.exe", "*.dll"],
    ]

    public private(set) var values: [String: Any]

    public init(_ overrides: [String: Any] = [:]) {
        values = Settings.defaults.merging(overrides) { $1 }
    }

    /// Parses JSON that may contain comments and trailing commas.
    public static func parse(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) as? [String: Any]
    }

    public static func load(path: String) -> Settings? {
        guard let d = FileManager.default.contents(atPath: path), let o = parse(d) else { return nil }
        return Settings(o)
    }

    public func serialized() -> Data {
        (try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    public func set(_ key: String, _ value: Any) { values[key] = value }

    public func string(_ k: String) -> String { values[k] as? String ?? Settings.defaults[k] as? String ?? "" }
    public func int(_ k: String) -> Int { (values[k] as? NSNumber)?.intValue ?? (Settings.defaults[k] as? Int ?? 0) }
    public func double(_ k: String) -> Double { (values[k] as? NSNumber)?.doubleValue ?? Double(int(k)) }
    public func bool(_ k: String) -> Bool {
        if let b = values[k] as? Bool { return b }
        return Settings.defaults[k] as? Bool ?? false
    }
    public func strings(_ k: String) -> [String] { values[k] as? [String] ?? Settings.defaults[k] as? [String] ?? [] }
    public func ints(_ k: String) -> [Int] { (values[k] as? [NSNumber])?.map { $0.intValue } ?? [] }
    public func map(_ k: String) -> [String: String] { values[k] as? [String: String] ?? [:] }

    public var drawWhitespace: String {
        if let s = values["draw_white_space"] as? String { return s }
        if let a = values["draw_white_space"] as? [String] { return a.contains("selection") ? "selection" : (a.isEmpty ? "none" : "all") }
        return "selection"
    }

    public var trimOnSave: Bool {
        if let b = values["trim_trailing_white_space_on_save"] as? Bool { return b }
        let s = string("trim_trailing_white_space_on_save")
        return s == "all" || s == "not_on_caret"
    }

    /// Builds initial settings from an existing Sublime Text user directory, if present.
    public static func importSublime(userDir: String) -> [String: Any] {
        var out: [String: Any] = [:]
        let fm = FileManager.default
        if let d = fm.contents(atPath: userDir + "/Preferences.sublime-settings"), let prefs = parse(d) {
            for (k, v) in prefs where defaults[k] != nil { out[k] = v }
            if let cs = prefs["color_scheme"] as? String, cs.hasPrefix("Packages/") {
                let path = ((userDir as NSString).deletingLastPathComponent as NSString).appendingPathComponent(String(cs.dropFirst("Packages/".count)))
                out["color_scheme"] = fm.fileExists(atPath: path) ? path : ""
            }
        }
        var exts: [String: String] = [:]
        for f in (try? fm.contentsOfDirectory(atPath: userDir)) ?? [] where f.hasSuffix(".sublime-settings") && f != "Preferences.sublime-settings" {
            guard let d = fm.contents(atPath: userDir + "/" + f), let o = parse(d), let list = o["extensions"] as? [String] else { continue }
            let syntax = (f as NSString).deletingPathExtension
            for e in list { exts[e.lowercased()] = syntax }
        }
        if !exts.isEmpty { out["file_extensions"] = exts }
        return out
    }
}
