import AppKit
import KilnCore

private let ctFontKey = NSAttributedString.Key(kCTFontAttributeName as String)
private let ctColorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
private let maxDisplayCols = 10_000

/// Geometry for one rendered line: maps UTF-16 columns to x offsets and back.
struct LineLayout {
    var line: CTLine?
    var mono: Bool
    var cw: CGFloat
    var map: [Int]?
    var len: Int

    func x(_ col: Int) -> CGFloat {
        let c = max(0, min(col, len))
        let d = map?[c] ?? c
        if mono { return CGFloat(d) * cw }
        guard let line else { return 0 }
        return CTLineGetOffsetForStringIndex(line, d, nil)
    }

    func col(atX x: CGFloat) -> Int {
        var d: Int
        if mono {
            d = max(0, Int((x / cw).rounded()))
        } else {
            guard let line else { return 0 }
            d = CTLineGetStringIndexForPosition(line, CGPoint(x: max(0, x), y: 0))
            if d == kCFNotFound { return len }
        }
        guard let map else { return max(0, min(len, d)) }
        d = min(d, map[len])
        var lo = 0, hi = len
        while lo < hi {
            let m = (lo + hi) / 2
            if map[m] < d { lo = m + 1 } else { hi = m }
        }
        if lo > 0 && map[lo] > d && d - map[lo - 1] < map[lo] - d { lo -= 1 }
        return lo
    }
}

final class EditorView: NSView, NSTextInputClient {
    weak var pane: EditorPane?
    var doc = Document()
    private(set) var scheme = ColorScheme.monokai()
    private(set) var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var italicFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private(set) var cw: CGFloat = 8
    private(set) var lh: CGFloat = 16
    private(set) var baseline: CGFloat = 12
    let inset: CGFloat = 6

    var whitespaceMode = "selection"
    var rulers: [Int] = []
    var highlightLine = false
    var scrollPastEnd = true
    var findRegex: Query? { didSet { needsDisplay = true } }

    private(set) var kindColors: [CGColor] = []
    private var kindItalic: [Bool] = []
    private(set) var fgColor = CGColor(gray: 1, alpha: 1)
    private(set) var bgColor = CGColor(gray: 0, alpha: 1)
    private var selColor = CGColor(gray: 0.3, alpha: 1)
    private var caretColor = CGColor(gray: 1, alpha: 1)
    private var lineHLColor = CGColor(gray: 0.2, alpha: 1)
    private var findColor = CGColor(gray: 1, alpha: 1)
    private var bracketColor = CGColor(gray: 1, alpha: 0.6)
    private var wsColor = CGColor(gray: 1, alpha: 0.25)
    private var rulerColor = CGColor(gray: 1, alpha: 0.1)

    private var caretOn = true
    private var blink: Timer?
    private var markedLen = 0
    private var lastVersion = -1
    private var bracketCache: (version: Int, head: Pos, result: (Pos, Pos)?)?
    static var lineClipboard: String?

    private enum Drag { case none, char, word, line, column }
    private var drag = Drag.none
    private var dragAnchor = Pos(0, 0)
    private var dragBase: Sel?
    private var dragOthers: [Sel] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    // MARK: Configuration

    func setFont(name: String, size: CGFloat) {
        font = NSFont(name: name, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        italicFont = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        cw = ("M" as NSString).size(withAttributes: [.font: font]).width
        let a = font.ascender, d = -font.descender
        lh = ceil(a + d + font.leading)
        baseline = floor((lh - (a + d)) / 2 + a)
        updateSize()
        needsDisplay = true
    }

    func setScheme(_ s: ColorScheme) {
        scheme = s
        fgColor = NSColor(rgba: s.foreground).cgColor
        bgColor = NSColor(rgba: s.background).cgColor
        selColor = NSColor(rgba: s.selection).cgColor
        caretColor = NSColor(rgba: s.caret).cgColor
        lineHLColor = NSColor(rgba: s.lineHighlight).cgColor
        findColor = NSColor(rgba: s.findHighlight).cgColor
        bracketColor = NSColor(rgba: s.bracketsForeground).cgColor
        wsColor = NSColor(rgba: s.foreground).withAlphaComponent(0.22).cgColor
        rulerColor = NSColor(rgba: s.foreground).withAlphaComponent(0.10).cgColor
        kindColors = TokenKind.allCases.map { NSColor(rgba: s.style($0).fg ?? s.foreground).cgColor }
        kindItalic = TokenKind.allCases.map { s.style($0).italic }
        needsDisplay = true
    }

    // MARK: Layout

    func layout(_ l: Int) -> LineLayout {
        var s = doc.buffer.lines[l]
        var len = s.utf16.count
        if len == 0 { return LineLayout(line: nil, mono: true, cw: cw, map: nil, len: 0) }
        if len > maxDisplayCols { s = s.sub(0, maxDisplayCols); len = s.utf16.count }
        var mono = true, hasTab = false
        for b in s.utf8 {
            if b == 9 { hasTab = true } else if b >= 0x80 { mono = false; break }
        }
        if !mono { hasTab = s.utf16.contains(9) }
        var display = s
        var map: [Int]? = nil
        if hasTab {
            var m: [Int] = []
            m.reserveCapacity(len + 1)
            var d: [UInt16] = []
            let ts = max(1, doc.buffer.tabSize)
            for c in s.utf16 {
                m.append(d.count)
                if c == 9 {
                    for _ in 0..<(ts - d.count % ts) { d.append(32) }
                } else {
                    d.append(c)
                }
            }
            m.append(d.count)
            map = m
            display = String(utf16CodeUnits: d, count: d.count)
        }
        let attr = NSMutableAttributedString(string: display, attributes: [ctFontKey: font, ctColorKey: fgColor])
        let dlen = attr.length
        for t in doc.highlighter.tokens(l, doc.buffer.lines) {
            var a = t.start, b = t.start + t.length
            if a >= len { break }
            b = min(b, len)
            if let m = map { a = m[a]; b = m[b] }
            guard b > a, b <= dlen else { continue }
            let k = Int(t.kind.rawValue)
            let r = NSRange(location: a, length: b - a)
            attr.addAttribute(ctColorKey, value: kindColors[k], range: r)
            if kindItalic[k] { attr.addAttribute(ctFontKey, value: italicFont, range: r) }
        }
        return LineLayout(line: CTLineCreateWithAttributedString(attr), mono: mono, cw: cw, map: map, len: len)
    }

    func updateSize() {
        guard let clip = enclosingScrollView?.contentView else { return }
        var h = CGFloat(doc.buffer.lines.count) * lh
        if scrollPastEnd { h += max(0, clip.bounds.height - lh * 2) }
        h = max(h, clip.bounds.height)
        let w = max(clip.bounds.width, inset * 2 + CGFloat(min(doc.maxCols, maxDisplayCols) + 4) * cw)
        if abs(frame.width - w) > 0.5 || abs(frame.height - h) > 0.5 { setFrameSize(NSSize(width: w, height: h)) }
    }

    func pos(at pt: NSPoint) -> Pos {
        let l = max(0, min(doc.buffer.lines.count - 1, Int(floor(pt.y / lh))))
        return doc.buffer.clamp(Pos(l, layout(l).col(atX: pt.x - inset)))
    }

    func caretRect(_ p: Pos) -> NSRect {
        NSRect(x: inset + layout(p.line).x(p.col) - 1, y: CGFloat(p.line) * lh, width: 2, height: lh)
    }

    func reveal(_ p: Pos, center: Bool = false) {
        updateSize()
        guard p.line < doc.buffer.lines.count else { return }
        let x = inset + layout(p.line).x(p.col)
        var r = NSRect(x: max(0, x - cw * 6), y: CGFloat(p.line) * lh, width: cw * 12, height: lh)
        if x < visibleRect.width - cw * 8 { r.origin.x = 0 }
        let comfortable = visibleRect.insetBy(dx: 0, dy: lh * 2)
        if center && !(r.minY >= comfortable.minY && r.maxY <= comfortable.maxY) {
            let vh = visibleRect.height
            r.origin.y = r.midY - vh / 2
            r.size.height = vh
        } else {
            r = r.insetBy(dx: 0, dy: -lh * 2)
        }
        scrollToVisible(r.intersection(bounds))
    }

    var visibleLineCount: Int { max(1, Int(visibleRect.height / lh)) }

    /// Call after any buffer or selection change made through this view.
    func changed(reveal shouldReveal: Bool = true, center: Bool = false) {
        let buf = doc.buffer
        caretOn = true
        if buf.version != lastVersion {
            lastVersion = buf.version
            if !doc.scratch { doc.transient = false }
            if buf.lines.count < 50_000 {
                doc.measure()
            } else {
                for s in buf.selections.prefix(200) { doc.maxCols = max(doc.maxCols, buf.lineLen(s.head.line)) }
            }
            updateSize()
        }
        if shouldReveal {
            let p = buf.revealHint ?? buf.selections.last!.head
            reveal(buf.clamp(p), center: center)
        }
        buf.revealHint = nil
        needsDisplay = true
        pane?.editorChanged()
    }

    func documentSwitched() {
        lastVersion = doc.buffer.version
        markedLen = 0
        bracketCache = nil
        updateSize()
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let buf = doc.buffer
        ctx.setFillColor(bgColor)
        ctx.fill(dirty)
        let first = max(0, Int(floor(dirty.minY / lh)))
        let last = min(buf.lines.count - 1, Int(floor(dirty.maxY / lh)))
        if first <= last {
            drawLines(ctx, first, last, dirty)
        }
        ctx.setFillColor(rulerColor)
        for r in rulers {
            ctx.fill(CGRect(x: inset + CGFloat(r) * cw, y: dirty.minY, width: 1, height: dirty.height))
        }
    }

    private func drawLines(_ ctx: CGContext, _ first: Int, _ last: Int, _ dirty: NSRect) {
        let buf = doc.buffer
        let layouts = (first...last).map { layout($0) }
        let sels = buf.selections
        if highlightLine, sels.count == 1, sels[0].isEmpty, sels[0].head.line >= first, sels[0].head.line <= last {
            ctx.setFillColor(lineHLColor)
            ctx.fill(CGRect(x: dirty.minX, y: CGFloat(sels[0].head.line) * lh, width: dirty.width, height: lh))
        }

        ctx.setFillColor(selColor)
        var selCols: [Int: [(Int, Int)]] = [:]
        for s in sels where !s.isEmpty && s.end.line >= first && s.start.line <= last {
            let a = s.start, b = s.end
            for l in max(first, a.line)...min(last, b.line) {
                let lay = layouts[l - first]
                let c0 = l == a.line ? a.col : 0
                let c1 = l == b.line ? b.col : lay.len
                let x0 = lay.x(c0)
                var x1 = lay.x(c1)
                if l != b.line { x1 += cw }
                ctx.fill(CGRect(x: inset + x0, y: CGFloat(l) * lh, width: x1 - x0, height: lh))
                if whitespaceMode == "selection" { selCols[l, default: []].append((c0, c1)) }
            }
        }

        if let re = findRegex {
            ctx.setStrokeColor(findColor)
            ctx.setLineWidth(1)
            for l in first...last where buf.lineLen(l) <= maxDisplayCols {
                let lay = layouts[l - first]
                for m in buf.matches(re, line: l) {
                    let x0 = lay.x(m.location), x1 = lay.x(m.location + m.length)
                    ctx.stroke(CGRect(x: inset + x0, y: CGFloat(l) * lh, width: x1 - x0, height: lh).insetBy(dx: 0.5, dy: 0.5))
                }
            }
        }

        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for l in first...last {
            if let line = layouts[l - first].line {
                ctx.textPosition = CGPoint(x: inset, y: CGFloat(l) * lh + baseline)
                CTLineDraw(line, ctx)
            }
        }

        if whitespaceMode == "all" || !selCols.isEmpty {
            ctx.setFillColor(wsColor)
            let all = whitespaceMode == "all"
            for l in first...last {
                let ranges = all ? [] : (selCols[l] ?? [])
                if !all && ranges.isEmpty { continue }
                let lay = layouts[l - first]
                let mid = CGFloat(l) * lh + lh / 2
                var i = 0
                for c in buf.lines[l].utf16 {
                    defer { i += 1 }
                    if i >= lay.len { break }
                    guard c == 32 || c == 9 else { continue }
                    if !all && !ranges.contains(where: { i >= $0.0 && i < $0.1 }) { continue }
                    let x = inset + lay.x(i)
                    if x > dirty.maxX { break }
                    if c == 32 {
                        ctx.fill(CGRect(x: x + cw / 2 - 0.75, y: mid - 0.75, width: 1.5, height: 1.5))
                    } else {
                        let x1 = inset + lay.x(i + 1)
                        ctx.fill(CGRect(x: x + 2, y: mid - 0.5, width: max(1, x1 - x - 4), height: 1))
                    }
                }
            }
        }

        if sels.count == 1, sels[0].isEmpty {
            let head = sels[0].head
            if bracketCache?.version != buf.version || bracketCache?.head != head {
                bracketCache = (buf.version, head, buf.matchingBracket(near: head))
            }
            if let (a, b) = bracketCache?.result {
                ctx.setFillColor(bracketColor)
                for p in [a, b] where p.line >= first && p.line <= last {
                    let lay = layouts[p.line - first]
                    let x0 = lay.x(p.col), x1 = lay.x(p.col + 1)
                    ctx.fill(CGRect(x: inset + x0, y: CGFloat(p.line + 1) * lh - 2, width: x1 - x0, height: 1))
                }
            }
        }

        let focused = window?.firstResponder === self && window?.isKeyWindow == true
        if caretOn || !focused {
            ctx.setFillColor(caretColor)
            if !focused { ctx.setAlpha(0.5) }
            for s in sels where s.head.line >= first && s.head.line <= last {
                let x = inset + layouts[s.head.line - first].x(s.head.col)
                ctx.fill(CGRect(x: x - 1, y: CGFloat(s.head.line) * lh, width: 2, height: lh))
            }
            ctx.setAlpha(1)
        }
    }

    // MARK: Caret blinking

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        blink?.invalidate()
        guard window != nil else { return }
        blink = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.firstResponder === self else { return }
                self.caretOn.toggle()
                let sels = self.doc.buffer.selections
                if sels.count > 64 { self.needsDisplay = true; return }
                for s in sels { self.setNeedsDisplay(self.caretRect(s.head).insetBy(dx: -1, dy: 0)) }
            }
        }
    }

    override func becomeFirstResponder() -> Bool { caretOn = true; needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .iBeam) }

    // MARK: Mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let buf = doc.buffer
        let p = pos(at: convert(e.locationInWindow, from: nil))
        let m = e.modifierFlags
        let cmd = m.contains(.command)
        dragOthers = cmd ? buf.selections : []
        dragBase = nil
        if e.clickCount == 2, doc.scratch, pane?.controller?.openFindResult(line: p.line) == true { drag = .none; return }
        if m.contains(.option) {
            drag = .column; dragAnchor = p
            buf.columnSelect(from: p, to: p)
        } else if e.clickCount == 2 {
            let r = buf.wordRange(at: p)
            let s = Sel(anchor: r.start, head: r.end)
            drag = .word; dragBase = s
            buf.setSelections(dragOthers + [s])
        } else if e.clickCount >= 3 {
            let end = p.line < buf.lines.count - 1 ? Pos(p.line + 1, 0) : Pos(p.line, buf.lineLen(p.line))
            let s = Sel(anchor: Pos(p.line, 0), head: end)
            drag = .line; dragBase = s
            buf.setSelections(dragOthers + [s])
        } else if m.contains(.shift) {
            let last = buf.selections.last!
            drag = .char; dragAnchor = last.anchor
            dragOthers = Array(buf.selections.dropLast())
            buf.setSelections(dragOthers + [Sel(anchor: last.anchor, head: p)])
        } else if cmd, buf.selections.count > 1, let i = buf.selections.firstIndex(where: { $0.isEmpty && $0.head == p }) {
            var s = buf.selections
            s.remove(at: i)
            buf.setSelections(s)
            drag = .none
        } else {
            drag = .char; dragAnchor = p
            buf.setSelections(dragOthers + [Sel(p)])
        }
        changed(reveal: false)
    }

    override func mouseDragged(with e: NSEvent) {
        let buf = doc.buffer
        let p = pos(at: convert(e.locationInWindow, from: nil))
        switch drag {
        case .none: return
        case .column: buf.columnSelect(from: dragAnchor, to: p)
        case .char: buf.setSelections(dragOthers + [Sel(anchor: dragAnchor, head: p)])
        case .word, .line:
            guard let base = dragBase else { return }
            var r: Span
            if drag == .word { r = buf.wordRange(at: p) } else {
                r = (Pos(p.line, 0), p.line < buf.lines.count - 1 ? Pos(p.line + 1, 0) : Pos(p.line, buf.lineLen(p.line)))
            }
            let s = p < base.start ? Sel(anchor: base.end, head: r.start) : Sel(anchor: base.start, head: max(r.end, base.end))
            buf.setSelections(dragOthers + [s])
        }
        autoscroll(with: e)
        changed(reveal: false)
    }

    override func mouseUp(with e: NSEvent) { drag = .none }

    // MARK: Keyboard

    override func keyDown(with e: NSEvent) {
        NSCursor.setHiddenUntilMouseMoves(true)
        interpretKeyEvents([e])
    }

    override func doCommand(by selector: Selector) {
        let buf = doc.buffer
        var name = NSStringFromSelector(selector)
        var extend = false
        if name.hasSuffix("AndModifySelection:") {
            extend = true
            name = String(name.dropLast("AndModifySelection:".count)) + ":"
        }
        let page = max(1, visibleLineCount - 2)
        switch name {
        case "moveLeft:", "moveBackward:": buf.move(.left, extend: extend)
        case "moveRight:", "moveForward:": buf.move(.right, extend: extend)
        case "moveUp:": buf.move(.up, extend: extend)
        case "moveDown:": buf.move(.down, extend: extend)
        case "moveWordLeft:", "moveWordBackward:": buf.move(.wordLeft, extend: extend)
        case "moveWordRight:", "moveWordForward:": buf.move(.wordRight, extend: extend)
        case "moveToBeginningOfLine:", "moveToLeftEndOfLine:": buf.move(.lineStart, extend: extend)
        case "moveToEndOfLine:", "moveToRightEndOfLine:", "moveToEndOfParagraph:": buf.move(.lineEnd, extend: extend)
        case "moveToBeginningOfParagraph:": buf.move(.hardLineStart, extend: extend)
        case "moveToBeginningOfDocument:": buf.move(.docStart, extend: extend)
        case "moveToEndOfDocument:": buf.move(.docEnd, extend: extend)
        case "pageUp:", "scrollPageUp:", "moveParagraphBackward:": buf.move(.pageUp(page), extend: extend)
        case "pageDown:", "scrollPageDown:", "moveParagraphForward:": buf.move(.pageDown(page), extend: extend)
        case "scrollToBeginningOfDocument:": scroll(NSPoint(x: 0, y: 0)); return
        case "scrollToEndOfDocument:": scroll(NSPoint(x: 0, y: max(0, bounds.height - visibleRect.height))); return
        case "insertNewline:", "insertNewlineIgnoringFieldEditor:", "insertLineBreak:": buf.type("\n")
        case "insertTab:": buf.tab()
        case "insertBacktab:": buf.outdent()
        case "deleteBackward:": buf.delete(.backward)
        case "deleteForward:": buf.delete(.forward)
        case "deleteWordBackward:": buf.delete(.wordBackward)
        case "deleteWordForward:": buf.delete(.wordForward)
        case "deleteToBeginningOfLine:": buf.delete(.toLineStart)
        case "deleteToEndOfLine:", "deleteToEndOfParagraph:": buf.delete(.toLineEnd)
        case "cancelOperation:":
            if pane?.controller?.escape() != true { buf.singleSelection() }
        default:
            if responds(to: selector) { perform(selector, with: nil) }
            return
        }
        markedLen = 0
        changed()
    }

    // MARK: Standard edit actions

    @objc func copy(_ sender: Any?) {
        let r = doc.buffer.copyText()
        writeClipboard(r.text, r.isLines)
    }

    @objc func cut(_ sender: Any?) {
        let r = doc.buffer.cut()
        writeClipboard(r.text, r.isLines)
        changed()
    }

    private func writeClipboard(_ text: String, _ isLines: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        EditorView.lineClipboard = isLines ? text : nil
    }

    @objc func paste(_ sender: Any?) {
        guard let s = NSPasteboard.general.string(forType: .string) else { return }
        doc.buffer.paste(s, asLines: s == EditorView.lineClipboard)
        changed()
    }

    override func selectAll(_ sender: Any?) { doc.buffer.selectAll(); changed(reveal: false) }
    @objc func undo(_ sender: Any?) { doc.buffer.undo(); changed() }
    @objc func redo(_ sender: Any?) { doc.buffer.redo(); changed() }

    // MARK: NSTextInputClient

    private func replaceMarked(with s: String, mark: Bool) {
        let buf = doc.buffer
        if markedLen > 0 {
            buf.setSelections(buf.selections.map { Sel(anchor: Pos($0.head.line, max(0, $0.head.col - markedLen)), head: $0.head) })
            if s.isEmpty { buf.delete(.backward) } else { buf.insert(s) }
        } else if !s.isEmpty {
            if mark { buf.insert(s) } else { buf.type(s) }
        }
        markedLen = mark ? s.utf16.count : 0
        changed()
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let s = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        replaceMarked(with: s, mark: false)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let s = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        replaceMarked(with: s, mark: true)
    }

    func unmarkText() { markedLen = 0 }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { markedLen > 0 ? NSRange(location: 0, length: markedLen) : NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { markedLen > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { 0 }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let r = convert(caretRect(doc.buffer.selections[0].head), to: nil)
        return window?.convertToScreen(r) ?? .zero
    }
}

// MARK: - Gutter

final class GutterView: NSView {
    weak var pane: EditorPane?
    private var anchorLine = 0
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirty: NSRect) {
        guard let pane, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let e = pane.editor
        ctx.setFillColor(e.bgColor)
        ctx.fill(bounds)
        let buf = e.doc.buffer
        let oy = pane.scroll.contentView.bounds.minY
        let first = max(0, Int(floor(oy / e.lh)))
        let last = min(buf.lines.count - 1, Int(floor((oy + bounds.height) / e.lh)))
        guard first <= last else { return }
        var active = Set<Int>()
        for s in buf.selections.prefix(500) { active.insert(s.head.line) }
        let fg = NSColor(cgColor: e.fgColor) ?? .white
        let dim: [NSAttributedString.Key: Any] = [.font: e.font, .foregroundColor: fg.withAlphaComponent(0.38)]
        let bright: [NSAttributedString.Key: Any] = [.font: e.font, .foregroundColor: fg.withAlphaComponent(0.85)]
        for l in first...last {
            let s = String(l + 1) as NSString
            let w = CGFloat(s.length) * e.cw
            s.draw(at: NSPoint(x: bounds.width - e.cw - w, y: CGFloat(l) * e.lh - oy + e.baseline - e.font.ascender),
                   withAttributes: active.contains(l) ? bright : dim)
        }
    }

    private func line(_ e: NSEvent) -> Int {
        guard let pane else { return 0 }
        let y = convert(e.locationInWindow, from: nil).y + pane.scroll.contentView.bounds.minY
        return max(0, min(pane.editor.doc.buffer.lines.count - 1, Int(floor(y / pane.editor.lh))))
    }

    private func select(_ a: Int, _ b: Int) {
        guard let pane else { return }
        let buf = pane.editor.doc.buffer
        let lo = min(a, b), hi = max(a, b)
        let end = hi < buf.lines.count - 1 ? Pos(hi + 1, 0) : Pos(hi, buf.lineLen(hi))
        buf.setSelections([b < a ? Sel(anchor: end, head: Pos(lo, 0)) : Sel(anchor: Pos(lo, 0), head: end)])
        pane.editor.changed(reveal: false)
    }

    override func mouseDown(with e: NSEvent) {
        guard let pane else { return }
        window?.makeFirstResponder(pane.editor)
        anchorLine = line(e)
        select(anchorLine, anchorLine)
    }

    override func mouseDragged(with e: NSEvent) { select(anchorLine, line(e)) }
}

// MARK: - Minimap

/// The scaled-down overview of the whole file on the right edge. Each line is drawn as
/// colored bars following the syntax colors; the lighter box is the visible region.
final class MinimapView: NSView {
    weak var pane: EditorPane?
    static let width: CGFloat = 110
    private let pitch: CGFloat = 3
    private let barH: CGFloat = 2
    private let charW: CGFloat = 1
    private var hovering = false
    private var dragOffset: CGFloat?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    private struct Geometry {
        var offset: CGFloat      // minimap content scrolled out above the top
        var boxY: CGFloat        // viewport box, in view coordinates
        var boxH: CGFloat
        var maxScroll: CGFloat
        var content: CGFloat
    }

    private func geometry() -> Geometry? {
        guard let pane else { return nil }
        let e = pane.editor
        let clip = pane.scroll.contentView.bounds
        let lines = CGFloat(e.doc.buffer.lines.count)
        let content = lines * pitch
        let maxScroll = max(0, e.frame.height - clip.height)
        let frac = maxScroll > 0 ? min(1, max(0, clip.minY / maxScroll)) : 0
        let boxH = max(8, clip.height / e.lh * pitch)
        // Sublime-style: the box travels the full height while the content slides under it.
        let span = content + max(0, boxH - pitch * 2)
        let offset = span > bounds.height ? frac * (span - bounds.height) : 0
        let boxY = clip.minY / e.lh * pitch - offset
        return Geometry(offset: offset, boxY: boxY, boxH: boxH, maxScroll: maxScroll, content: content)
    }

    override func draw(_ dirty: NSRect) {
        guard let pane, let g = geometry(), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let e = pane.editor
        let buf = e.doc.buffer
        ctx.setFillColor(e.bgColor)
        ctx.fill(bounds)

        let first = max(0, Int(floor(g.offset / pitch)))
        let last = min(buf.lines.count - 1, Int(ceil((g.offset + bounds.height) / pitch)))
        let maxCols = Int((bounds.width - 6) / charW)
        let tab = max(1, buf.tabSize)
        let colors = e.kindColors
        ctx.setAlpha(0.62)
        if first <= last {
            for l in first...last {
                let line = buf.lines[l]
                if line.isEmpty { continue }
                let y = CGFloat(l) * pitch - g.offset
                let toks = e.doc.highlighter.tokens(l, buf.lines)
                var ti = 0
                var col = 0, i = 0
                var runStart = -1
                var runColor = e.fgColor
                func flush(_ end: Int) {
                    if runStart >= 0 {
                        ctx.setFillColor(runColor)
                        ctx.fill(CGRect(x: 4 + CGFloat(runStart) * charW, y: y, width: CGFloat(end - runStart) * charW, height: barH))
                        runStart = -1
                    }
                }
                for c in line.utf16 {
                    if col >= maxCols { break }
                    if c == 32 || c == 9 {
                        flush(col)
                        col += c == 9 ? tab - col % tab : 1
                    } else {
                        while ti < toks.count && toks[ti].start + toks[ti].length <= i { ti += 1 }
                        let color = (ti < toks.count && toks[ti].start <= i) ? colors[Int(toks[ti].kind.rawValue)] : e.fgColor
                        if runStart >= 0 && color != runColor { flush(col) }
                        if runStart < 0 { runStart = col; runColor = color }
                        col += 1
                    }
                    i += 1
                }
                flush(min(col, maxCols))
            }
        }
        ctx.setAlpha(1)
        ctx.setFillColor(NSColor(cgColor: e.fgColor)!.withAlphaComponent(hovering || dragOffset != nil ? 0.16 : 0.09).cgColor)
        ctx.fill(CGRect(x: 0, y: g.boxY, width: bounds.width, height: g.boxH))
        ctx.setFillColor(NSColor(cgColor: e.fgColor)!.withAlphaComponent(0.06).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 1, height: bounds.height))
    }

    private func scrollTo(boxTop y: CGFloat) {
        guard let pane, let g = geometry() else { return }
        let e = pane.editor
        let track = bounds.height - g.boxH
        var target: CGFloat
        let span = g.content + max(0, g.boxH - pitch * 2)
        if span > bounds.height, track > 0 {
            target = min(1, max(0, y / track)) * g.maxScroll
        } else {
            target = y / pitch * e.lh
        }
        target = min(g.maxScroll, max(0, target))
        e.scroll(NSPoint(x: pane.scroll.contentView.bounds.minX, y: target))
        pane.scroll.reflectScrolledClipView(pane.scroll.contentView)
    }

    override func mouseDown(with e: NSEvent) {
        guard let g = geometry() else { return }
        let y = convert(e.locationInWindow, from: nil).y
        if y >= g.boxY && y <= g.boxY + g.boxH {
            dragOffset = y - g.boxY
        } else {
            dragOffset = g.boxH / 2
            scrollTo(boxTop: y - g.boxH / 2)
        }
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard let d = dragOffset else { return }
        scrollTo(boxTop: convert(e.locationInWindow, from: nil).y - d)
    }

    override func mouseUp(with e: NSEvent) { dragOffset = nil; needsDisplay = true }

    override func scrollWheel(with event: NSEvent) { pane?.scroll.scrollWheel(with: event) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
}

// MARK: - Pane (gutter + scrolling editor + minimap)

final class EditorPane: NSView {
    let scroll = NSScrollView()
    let editor = EditorView()
    let gutter = GutterView()
    let minimap = MinimapView()
    weak var controller: MainController?
    var showMinimap = true { didSet { needsLayout = true } }
    var showLineNumbers = true { didSet { needsLayout = true } }
    private var gutterDigits = 0

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        editor.pane = self; gutter.pane = self; minimap.pane = self
        clipsToBounds = true
        gutter.clipsToBounds = true
        minimap.clipsToBounds = true
        scroll.documentView = editor
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        addSubview(scroll); addSubview(gutter); addSubview(minimap)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func scrolled() {
        gutter.needsDisplay = true
        minimap.needsDisplay = true
    }

    private var digits: Int { max(2, String(editor.doc.buffer.lines.count).count) }

    override func layout() {
        super.layout()
        gutterDigits = digits
        let gw: CGFloat = showLineNumbers ? ceil(CGFloat(gutterDigits + 2) * editor.cw + 4) : 0
        let mw: CGFloat = showMinimap ? MinimapView.width : 0
        gutter.isHidden = !showLineNumbers
        minimap.isHidden = !showMinimap
        gutter.frame = NSRect(x: 0, y: 0, width: gw, height: bounds.height)
        minimap.frame = NSRect(x: bounds.width - mw, y: 0, width: mw, height: bounds.height)
        scroll.frame = NSRect(x: gw, y: 0, width: max(0, bounds.width - gw - mw), height: bounds.height)
        editor.updateSize()
    }

    func applyAppearance() {
        scroll.backgroundColor = NSColor(cgColor: editor.bgColor) ?? .black
        needsLayout = true
        gutter.needsDisplay = true
        minimap.needsDisplay = true
        editor.needsDisplay = true
    }

    func setDocument(_ d: Document) {
        if editor.doc !== d {
            editor.doc.scrollY = scroll.contentView.bounds.minY
            editor.doc = d
        }
        editor.documentSwitched()
        needsLayout = true
        layoutSubtreeIfNeeded()
        editor.scroll(NSPoint(x: 0, y: d.scrollY))
        gutter.needsDisplay = true
        minimap.needsDisplay = true
    }

    func editorChanged() {
        if digits != gutterDigits { needsLayout = true }
        gutter.needsDisplay = true
        minimap.needsDisplay = true
        controller?.editorChanged()
    }
}
