import Foundation

public enum TextEncoding: String {
    case utf8 = "UTF-8"
    case utf16 = "UTF-16"
    case latin1 = "Western (ISO 8859-1)"
}

/// Line-array text buffer with multiple selections and grouped undo.
public final class TextBuffer {
    public private(set) var lines: [String] = [""]
    public internal(set) var selections: [Sel] = [Sel(Pos(0, 0))]
    /// Bumps on every content change.
    public private(set) var version = 0
    /// Identity of the current content state; undo/redo restore earlier identities.
    public private(set) var revision = 0
    private var nextRevision = 1
    public var savedRevision = 0
    public var isDirty: Bool { revision != savedRevision }

    public var tabSize = 4
    public var useSpaces = true
    public var autoIndent = true
    public var autoPair = true
    public var colonIndent = false
    public var lineEnding = "\n"
    public var encoding: TextEncoding = .utf8
    public var hasBOM = false

    /// Called with the first changed line whenever content changes.
    public var onChange: ((Int) -> Void)?
    /// Position the view should scroll to after the current command.
    public var revealHint: Pos?

    var occurrenceWholeWord = false
    var lastAdded: Pos?

    struct Group {
        var steps: [[Edit]]
        var selBefore: [Sel]
        var selAfter: [Sel]
        var revBefore: Int
        var revAfter: Int
    }
    private var undoStack: [Group] = []
    private var redoStack: [Group] = []
    private var coalesceOpen = false

    public init() {}
    public convenience init(_ text: String) { self.init(); setText(text) }

    // MARK: Loading and saving

    public func setText(_ text: String) {
        var t = text
        if t.utf16.contains(13) {
            lineEnding = t.range(of: "\r\n") != nil ? "\r\n" : "\n"
            t = t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        resetLines(t.components(separatedBy: "\n"))
    }

    /// Fast path for file contents: splits raw bytes on newlines without an intermediate String.
    public func load(_ data: Data) {
        encoding = .utf8; hasBOM = false; lineEnding = "\n"
        if data.count >= 2, (data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xFE)
            || (data[data.startIndex] == 0xFE && data[data.startIndex + 1] == 0xFF),
            let s = String(data: data, encoding: .utf16) {
            setText(s); encoding = .utf16; return
        }
        var out: [String] = []
        var crlf = false, ok = true, bom = false
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { out = [""]; return }
            let n = raw.count
            var p = 0
            if n >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF { p = 3; bom = true }
            out.reserveCapacity(n / 32 + 16)
            while true {
                let nl = n > p ? memchr(base + p, 10, n - p) : nil
                let end = nl.map { UnsafeRawPointer($0) - base } ?? n
                var e = end
                if e > p && raw[e - 1] == 13 { e -= 1; if out.isEmpty { crlf = true } }
                let slice = UnsafeBufferPointer(start: (base + p).assumingMemoryBound(to: UInt8.self), count: e - p)
                guard let s = String(validating: slice, as: UTF8.self) else { ok = false; break }
                out.append(s)
                if nl == nil { break }
                p = end + 1
            }
        }
        if !ok {
            setText(String(data: data, encoding: .isoLatin1) ?? "")
            encoding = .latin1
            return
        }
        hasBOM = bom
        lineEnding = crlf ? "\r\n" : "\n"
        resetLines(out)
    }

    public func dataForSave() -> Data {
        let s = lines.joined(separator: lineEnding)
        switch encoding {
        case .utf8:
            var d = hasBOM ? Data([0xEF, 0xBB, 0xBF]) : Data()
            d.append(Data(s.utf8))
            return d
        case .utf16: return s.data(using: .utf16) ?? Data(s.utf8)
        case .latin1: return s.data(using: .isoLatin1, allowLossyConversion: true) ?? Data(s.utf8)
        }
    }

    private func resetLines(_ l: [String]) {
        lines = l.isEmpty ? [""] : l
        selections = [Sel(Pos(0, 0))]
        undoStack = []; redoStack = []
        revision = nextRevision; nextRevision += 1
        savedRevision = revision
        version += 1
        onChange?(0)
    }

    public var text: String { lines.joined(separator: "\n") }
    public func markSaved() { savedRevision = revision; coalesceOpen = false }
    public func markDirty() { savedRevision = -1 }

    // MARK: Basic access

    public func lineLen(_ l: Int) -> Int { lines[l].utf16.count }
    public var lastPos: Pos { Pos(lines.count - 1, lineLen(lines.count - 1)) }

    public func text(_ s: Pos, _ e: Pos) -> String {
        if s.line == e.line { return lines[s.line].sub(s.col, e.col) }
        var out = [lines[s.line].sub(s.col, .max)]
        out.append(contentsOf: lines[(s.line + 1)..<e.line])
        out.append(lines[e.line].sub(0, e.col))
        return out.joined(separator: "\n")
    }

    public func clamp(_ p: Pos) -> Pos {
        let l = max(0, min(p.line, lines.count - 1))
        var c = max(0, min(p.col, lineLen(l)))
        if c > 0 && c < lineLen(l) {
            let u = (lines[l] as NSString).character(at: c)
            if u >= 0xDC00 && u <= 0xDFFF { c -= 1 }
        }
        return Pos(l, c)
    }

    // MARK: Selections

    func normalized(_ sels: [Sel]) -> [Sel] {
        var s = sels.map { sel -> Sel in
            var n = Sel(anchor: clamp(sel.anchor), head: clamp(sel.head))
            n.goal = sel.goal
            return n
        }
        if s.isEmpty { return [Sel(Pos(0, 0))] }
        if s.count == 1 { return s }
        s.sort { $0.start < $1.start }
        var out: [Sel] = [s[0]]
        for n in s.dropFirst() {
            let cur = out[out.count - 1]
            if n.start < cur.end || (n.start == cur.end && (n.isEmpty || cur.isEmpty)) {
                let a = cur.start, b = max(cur.end, n.end)
                var m = cur.head < cur.anchor ? Sel(anchor: b, head: a) : Sel(anchor: a, head: b)
                m.goal = cur.goal
                out[out.count - 1] = m
            } else {
                out.append(n)
            }
        }
        return out
    }

    public func setSelections(_ s: [Sel]) {
        selections = normalized(s)
        coalesceOpen = false
        occurrenceWholeWord = false
        lastAdded = nil
    }

    // MARK: Editing core

    private func replaceRaw(_ s: Pos, _ e: Pos, _ text: String) -> Pos {
        let prefix = lines[s.line].sub(0, s.col)
        let suffix = lines[e.line].sub(e.col, .max)
        if !text.utf16.contains(10) {
            let joined = prefix + text + suffix
            if s.line == e.line { lines[s.line] = joined } else { lines.replaceSubrange(s.line...e.line, with: [joined]) }
            return Pos(s.line, s.col + text.utf16.count)
        }
        var parts = text.components(separatedBy: "\n")
        let lastLen = parts[parts.count - 1].utf16.count
        parts[0] = prefix + parts[0]
        parts[parts.count - 1] += suffix
        lines.replaceSubrange(s.line...e.line, with: parts)
        return Pos(s.line + parts.count - 1, lastLen)
    }

    /// Applies ascending, non-overlapping edits given in pre-edit coordinates.
    /// Returns the inverse edits and the resulting spans, both in post-edit coordinates.
    private func rawApply(_ edits: [Edit]) -> (inverse: [Edit], spans: [Span]) {
        var inverse: [Edit] = [], spans: [Span] = []
        inverse.reserveCapacity(edits.count); spans.reserveCapacity(edits.count)
        var lineDelta = 0, colDelta = 0, lastEndLine = -1
        for e in edits {
            let s = Pos(e.start.line + lineDelta, e.start.col + (e.start.line == lastEndLine ? colDelta : 0))
            let en = Pos(e.end.line + lineDelta, e.end.col + (e.end.line == lastEndLine ? colDelta : 0))
            let old = text(s, en)
            let newEnd = replaceRaw(s, en, e.text)
            inverse.append(Edit(s, newEnd, old))
            spans.append((s, newEnd))
            lineDelta = newEnd.line - e.end.line
            colDelta = newEnd.col - e.end.col
            lastEndLine = e.end.line
        }
        version += 1
        if let first = edits.first { onChange?(first.start.line) }
        return (inverse, spans)
    }

    /// Applies edits as one undoable step. `after` receives the post-edit span of each edit
    /// and returns the new selections.
    public func transact(_ edits: [Edit], coalesce: Bool = false, _ after: ([Span]) -> [Sel]) {
        if edits.allSatisfy({ $0.start == $0.end && $0.text.isEmpty }) {
            selections = normalized(after(edits.map { ($0.start, $0.start) }))
            return
        }
        let before = selections, revBefore = revision
        let r = rawApply(edits)
        revision = nextRevision; nextRevision += 1
        let sels = normalized(after(r.spans))
        selections = sels
        redoStack.removeAll()
        if coalesce, coalesceOpen, var g = undoStack.last, g.revAfter == revBefore {
            g.steps.append(r.inverse); g.selAfter = sels; g.revAfter = revision
            undoStack[undoStack.count - 1] = g
        } else {
            undoStack.append(Group(steps: [r.inverse], selBefore: before, selAfter: sels, revBefore: revBefore, revAfter: revision))
        }
        coalesceOpen = coalesce
        occurrenceWholeWord = false
        lastAdded = nil
    }

    /// Maps a pre-edit position to its post-edit position.
    func mapper(_ edits: [Edit], _ spans: [Span]) -> (Pos) -> Pos {
        return { p in
            var lo = 0, hi = edits.count
            while lo < hi {
                let m = (lo + hi) / 2
                if edits[m].start <= p { lo = m + 1 } else { hi = m }
            }
            if lo == 0 { return p }
            let e = edits[lo - 1], sp = spans[lo - 1]
            if p < e.end { return sp.end }
            if p.line == e.end.line { return Pos(sp.end.line, sp.end.col + p.col - e.end.col) }
            return Pos(sp.end.line + p.line - e.end.line, p.col)
        }
    }

    /// Applies edits and carries existing selections through them.
    public func transactMapped(_ edits: [Edit], coalesce: Bool = false) {
        if edits.isEmpty { return }
        let old = selections
        transact(edits, coalesce: coalesce) { spans in
            let m = mapper(edits, spans)
            return old.map { Sel(anchor: m($0.anchor), head: m($0.head)) }
        }
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public func undo() {
        guard let g = undoStack.popLast() else { return }
        var redoSteps: [[Edit]] = []
        for step in g.steps.reversed() { redoSteps.insert(rawApply(step).inverse, at: 0) }
        redoStack.append(Group(steps: redoSteps, selBefore: g.selBefore, selAfter: g.selAfter, revBefore: g.revBefore, revAfter: g.revAfter))
        selections = normalized(g.selBefore)
        revision = g.revBefore
        coalesceOpen = false
    }

    public func redo() {
        guard let g = redoStack.popLast() else { return }
        var undoSteps: [[Edit]] = []
        for step in g.steps { undoSteps.append(rawApply(step).inverse) }
        undoStack.append(Group(steps: undoSteps, selBefore: g.selBefore, selAfter: g.selAfter, revBefore: g.revBefore, revAfter: g.revAfter))
        selections = normalized(g.selAfter)
        revision = g.revAfter
        coalesceOpen = false
    }

    // MARK: Indentation detection

    /// Guesses (useSpaces, width) from the first lines of the buffer.
    public func detectIndentation() -> (spaces: Bool, size: Int)? {
        var tabs = 0, spaces = 0
        var widths: [Int: Int] = [:]
        var prev = 0
        for line in lines.prefix(2000) {
            var n = 0
            var sawTab = false
            for c in line.utf16 {
                if c == 32 { n += 1 } else if c == 9 { sawTab = true; break } else { break }
            }
            if sawTab { tabs += 1; continue }
            if n == line.utf16.count { continue }
            if n > 0 { spaces += 1 }
            let d = abs(n - prev)
            if d > 1 && d <= 8 { widths[d, default: 0] += 1 }
            prev = n
        }
        if tabs == 0 && spaces == 0 { return nil }
        if tabs > spaces { return (false, tabSize) }
        let best = widths.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
        return (true, best ?? tabSize)
    }
}
