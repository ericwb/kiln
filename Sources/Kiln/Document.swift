import AppKit
import KilnCore

final class Document {
    let buffer = TextBuffer()
    var url: URL?
    var untitledName = "untitled"
    private(set) var language: Language = Languages.plain
    let highlighter = Highlighter(Languages.plain)
    /// Preview tab opened by a single click; replaced by the next preview.
    var transient = false
    /// Generated content (e.g. find results) that never needs saving.
    var scratch = false
    var mtime: Date?
    var scrollY: CGFloat = 0
    var maxCols = 0

    init() {
        buffer.onChange = { [weak self] line in self?.highlighter.invalidate(from: line) }
    }

    var displayName: String { url?.lastPathComponent ?? untitledName }
    var isDirty: Bool { !scratch && buffer.isDirty }

    func setLanguage(_ l: Language) {
        language = l
        highlighter.language = l
        buffer.colonIndent = l.colonIndent
    }

    func measure() {
        var m = 0
        for l in buffer.lines { m = max(m, l.utf16.count) }
        maxCols = m
    }

    func configure(_ s: Settings, detect: Bool = true) {
        buffer.tabSize = max(1, s.int("tab_size"))
        buffer.useSpaces = s.bool("translate_tabs_to_spaces")
        buffer.autoIndent = s.bool("auto_indent")
        buffer.autoPair = s.bool("auto_match_enabled")
        if detect, s.bool("detect_indentation"), let d = buffer.detectIndentation() {
            buffer.useSpaces = d.spaces
            buffer.tabSize = d.size
        }
    }

    func detectLanguage(_ s: Settings) {
        setLanguage(Languages.detect(filename: url?.path ?? untitledName, firstLine: buffer.lines.first ?? "", overrides: s.map("file_extensions")))
    }

    static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
