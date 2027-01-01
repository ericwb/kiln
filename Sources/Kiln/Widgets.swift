import AppKit
import KilnCore

// MARK: - Tab bar

final class TabBarView: NSView {
    weak var controller: MainController?
    static let height: CGFloat = 32
    private var hover = -1
    private var hoverClose = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private var tabWidth: CGFloat {
        let n = max(1, controller?.docs.count ?? 1)
        return max(48, min(190, (bounds.width - 8) / CGFloat(n)))
    }

    private func hit(_ p: NSPoint) -> (index: Int, close: Bool) {
        guard let c = controller else { return (-1, false) }
        let w = tabWidth
        let i = Int(floor((p.x - 4) / w))
        guard p.x >= 4, i >= 0, i < c.docs.count else { return (-1, false) }
        return (i, p.x > 4 + CGFloat(i + 1) * w - 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = controller else { return }
        let ch = c.chrome
        ch.tabBarBg.setFill()
        bounds.fill()
        let w = tabWidth
        let base = NSFont.systemFont(ofSize: 12)
        let italic = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        for (i, d) in c.docs.enumerated() {
            let r = NSRect(x: 4 + CGFloat(i) * w, y: 4, width: w, height: bounds.height - 4)
            let isActive = i == c.active
            if isActive {
                NSColor(rgba: c.scheme.background).setFill()
                NSBezierPath(roundedRect: NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height + 6), xRadius: 6, yRadius: 6).fill()
            } else if i == hover {
                ch.tabHover.setFill()
                NSBezierPath(roundedRect: NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height + 6), xRadius: 6, yRadius: 6).fill()
            }
            let color = isActive ? (c.scheme.isDark ? NSColor(hex: 0xF0F0EA) : NSColor(hex: 0x1A1A1A)) : ch.tabText
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingMiddle
            let attrs: [NSAttributedString.Key: Any] = [.font: d.transient ? italic : base, .foregroundColor: color, .paragraphStyle: para]
            (d.displayName as NSString).draw(in: NSRect(x: r.minX + 12, y: r.minY + 6, width: r.width - 38, height: 17), withAttributes: attrs)
            let glyph: String? = d.isDirty ? "●" : ((isActive || i == hover) ? "×" : nil)
            if let g = glyph {
                let strong = i == hover && hoverClose
                let ga: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: d.isDirty ? 9 : 15, weight: .regular),
                    .foregroundColor: color.withAlphaComponent(strong ? 1 : 0.6),
                ]
                let size = (g as NSString).size(withAttributes: ga)
                (g as NSString).draw(at: NSPoint(x: r.maxX - 14 - size.width / 2, y: r.minY + 14 - size.height / 2), withAttributes: ga)
            }
        }
    }

    override func mouseDown(with e: NSEvent) {
        guard let c = controller else { return }
        let h = hit(convert(e.locationInWindow, from: nil))
        if h.index < 0 {
            if e.clickCount == 2 { c.newFile() }
            return
        }
        if h.close { c.closeTab(h.index) } else {
            if e.clickCount == 2 { c.docs[h.index].transient = false }
            c.select(h.index)
        }
    }

    override func otherMouseDown(with e: NSEvent) {
        let h = hit(convert(e.locationInWindow, from: nil))
        if h.index >= 0 { controller?.closeTab(h.index) }
    }

    override func rightMouseDown(with e: NSEvent) {
        guard let c = controller else { return }
        let h = hit(convert(e.locationInWindow, from: nil))
        guard h.index >= 0 else { return }
        let menu = NSMenu()
        func add(_ title: String, _ action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, action)
            menu.addItem(item)
        }
        let target = c.docs[h.index]
        add("Close") { c.closeTab(h.index) }
        add("Close Others") { c.closeDocs(c.docs.filter { $0 !== target }) }
        add("Close Tabs to the Right") { c.closeDocs(Array(c.docs.dropFirst(h.index + 1))) }
        if let url = target.url {
            menu.addItem(.separator())
            add("Copy File Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
            add("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        NSMenu.popUpContextMenu(menu, with: e, for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow], owner: self))
    }

    override func mouseMoved(with e: NSEvent) {
        let h = hit(convert(e.locationInWindow, from: nil))
        if h.index != hover || h.close != hoverClose { hover = h.index; hoverClose = h.close; needsDisplay = true }
    }

    override func mouseExited(with e: NSEvent) { hover = -1; needsDisplay = true }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}

// MARK: - Status bar

final class StatusBarView: NSView {
    weak var controller: MainController?
    static let height: CGFloat = 24
    var text = "" { didSet { needsDisplay = true } }
    private var flashText: String?
    private var flashToken = 0
    let indentButton = NSButton(title: "", target: nil, action: nil)
    let syntaxButton = NSButton(title: "", target: nil, action: nil)
    let infoLabel = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for b in [indentButton, syntaxButton] {
            b.isBordered = false
            b.font = .systemFont(ofSize: 11)
            b.target = self
            addSubview(b)
        }
        indentButton.action = #selector(indentMenu)
        syntaxButton.action = #selector(syntaxMenu)
        infoLabel.font = .systemFont(ofSize: 11)
        addSubview(infoLabel)
    }

    required init?(coder: NSCoder) { fatalError() }

    func flash(_ s: String) {
        flashText = s
        flashToken += 1
        let token = flashToken
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.flashToken == token else { return }
            self.flashText = nil
            self.needsDisplay = true
        }
    }

    func update(indent: String, syntax: String, info: String) {
        guard let ch = controller?.chrome else { return }
        for (b, t) in [(indentButton, indent), (syntaxButton, syntax)] {
            b.attributedTitle = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: ch.statusText])
            b.sizeToFit()
        }
        infoLabel.stringValue = info
        infoLabel.textColor = ch.statusText.withAlphaComponent(0.75)
        infoLabel.sizeToFit()
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        var x = bounds.width - 14
        for v in [syntaxButton, indentButton, infoLabel] as [NSView] {
            x -= v.frame.width
            v.frame.origin = NSPoint(x: x, y: (bounds.height - v.frame.height) / 2)
            x -= 18
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ch = controller?.chrome else { return }
        ch.statusBg.setFill()
        bounds.fill()
        let s = flashText.map { text.isEmpty ? $0 : "\($0)   —   \(text)" } ?? text
        (s as NSString).draw(at: NSPoint(x: 12, y: 5), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: ch.statusText])
    }

    @objc private func indentMenu() {
        guard let c = controller, let d = c.doc else { return }
        let menu = NSMenu()
        let spaces = ClosureMenuItem(title: "Indent Using Spaces") {
            d.buffer.useSpaces.toggle()
            c.editorChanged()
        }
        spaces.state = d.buffer.useSpaces ? .on : .off
        menu.addItem(spaces)
        menu.addItem(.separator())
        for n in [2, 3, 4, 8] {
            let item = ClosureMenuItem(title: "Tab Width: \(n)") {
                d.buffer.tabSize = n
                c.pane.editor.needsDisplay = true
                c.editorChanged()
            }
            item.state = d.buffer.tabSize == n ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: indentButton)
    }

    @objc private func syntaxMenu() {
        guard let c = controller, let d = c.doc else { return }
        let menu = NSMenu()
        for l in Languages.all.sorted(by: { $0.name < $1.name }) {
            let item = ClosureMenuItem(title: l.name) { c.setSyntax(l) }
            item.state = d.language === l ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: syntaxButton)
    }
}

// MARK: - Command palette / Goto Anything overlay

struct PaletteItem {
    var title: String
    var detail: String = ""
    var positions: [Int] = []
    var run: () -> Void
}

final class PaletteList: NSView {
    var items: [PaletteItem] = []
    var selected = 0
    var top = 0
    var chrome = Chrome.make(dark: true)
    var onPick: ((Int) -> Void)?
    static let rowH: CGFloat = 28
    static let maxRows = 14
    override var isFlipped: Bool { true }

    var visibleRows: Int { min(items.count, PaletteList.maxRows) }

    func ensureVisible() {
        if selected < top { top = selected }
        if selected >= top + PaletteList.maxRows { top = selected - PaletteList.maxRows + 1 }
        top = max(0, min(top, max(0, items.count - PaletteList.maxRows)))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !items.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: 13)
        let boldFont = NSFont.systemFont(ofSize: 13, weight: .bold)
        for row in 0..<visibleRows {
            let i = top + row
            guard i < items.count else { break }
            let item = items[i]
            let r = NSRect(x: 0, y: CGFloat(row) * PaletteList.rowH, width: bounds.width, height: PaletteList.rowH)
            if i == selected { chrome.panelSel.setFill(); r.fill() }
            let detailAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: chrome.panelDim]
            let detailW = min(bounds.width * 0.55, (item.detail as NSString).size(withAttributes: detailAttrs).width)
            let title = NSMutableAttributedString(string: item.title, attributes: [.font: font, .foregroundColor: chrome.panelText])
            for p in item.positions where p < title.length {
                title.addAttributes([.font: boldFont, .foregroundColor: chrome.panelMatch], range: NSRange(location: p, length: 1))
            }
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingMiddle
            title.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: title.length))
            title.draw(in: NSRect(x: 12, y: r.minY + 5, width: bounds.width - detailW - 36, height: 18))
            if !item.detail.isEmpty {
                let dp = NSMutableParagraphStyle()
                dp.lineBreakMode = .byTruncatingHead
                dp.alignment = .right
                var a = detailAttrs
                a[.paragraphStyle] = dp
                (item.detail as NSString).draw(in: NSRect(x: bounds.width - detailW - 12, y: r.minY + 7, width: detailW, height: 16), withAttributes: a)
            }
        }
    }

    override func mouseDown(with e: NSEvent) {
        let row = top + Int(convert(e.locationInWindow, from: nil).y / PaletteList.rowH)
        if row < items.count { onPick?(row) }
    }

    override func scrollWheel(with e: NSEvent) {
        top = max(0, min(max(0, items.count - PaletteList.maxRows), top - Int(e.scrollingDeltaY.rounded() / 3)))
        needsDisplay = true
    }
}

final class PaletteView: NSView, NSTextFieldDelegate {
    weak var controller: MainController?
    let field = NSTextField()
    let list = PaletteList()
    private var provider: ((String) -> [PaletteItem])?
    private var closing = false
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        shadow = NSShadow()
        layer?.shadowOpacity = 0.45
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        addSubview(field)
        addSubview(list)
        list.onPick = { [weak self] i in self?.list.selected = i; self?.commit() }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    var preferredHeight: CGFloat { 40 + CGFloat(list.visibleRows) * PaletteList.rowH + (list.items.isEmpty ? 0 : 4) }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: 12, y: 10, width: bounds.width - 24, height: 22)
        list.frame = NSRect(x: 0, y: 40, width: bounds.width, height: CGFloat(list.visibleRows) * PaletteList.rowH)
    }

    func applyChrome(_ ch: Chrome) {
        layer?.backgroundColor = ch.panelBg.cgColor
        layer?.borderColor = ch.border.cgColor
        field.textColor = ch.panelText
        list.chrome = ch
    }

    func show(text: String, placeholder: String, provider: @escaping (String) -> [PaletteItem]) {
        guard let ch = controller?.chrome else { return }
        self.provider = provider
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: ch.panelDim])
        field.stringValue = text
        isHidden = false
        refresh()
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    func close() {
        guard !isHidden, !closing else { return }
        closing = true
        isHidden = true
        provider = nil
        list.items = []
        if let c = controller, window?.firstResponder !== c.pane.editor { c.focusEditor() }
        closing = false
    }

    func refresh() {
        guard !isHidden else { return }
        list.items = provider?(field.stringValue) ?? []
        list.selected = 0
        list.top = 0
        list.needsDisplay = true
        superview?.needsLayout = true
        needsLayout = true
    }

    private func commit() {
        guard list.selected < list.items.count else { close(); return }
        let run = list.items[list.selected].run
        close()
        run()
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }
    func controlTextDidEndEditing(_ obj: Notification) { close() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch NSStringFromSelector(sel) {
        case "moveUp:": list.selected = max(0, list.selected - 1); list.ensureVisible()
        case "moveDown:": list.selected = min(list.items.count - 1, list.selected + 1); list.ensureVisible()
        case "scrollPageUp:", "pageUp:": list.selected = max(0, list.selected - PaletteList.maxRows); list.ensureVisible()
        case "scrollPageDown:", "pageDown:": list.selected = min(list.items.count - 1, list.selected + PaletteList.maxRows); list.ensureVisible()
        case "insertNewline:": commit()
        case "cancelOperation:": close()
        default: return false
        }
        return true
    }
}

// MARK: - Find / replace panel

final class FindBarView: NSView, NSTextFieldDelegate {
    enum Mode { case find, replace, files }
    weak var controller: MainController?
    private(set) var mode = Mode.find
    let regexBtn = NSButton(title: ".*", target: nil, action: nil)
    let caseBtn = NSButton(title: "Aa", target: nil, action: nil)
    let wordBtn = NSButton(title: "\u{201C}\u{201D}", target: nil, action: nil)
    let findField = NSTextField()
    let replaceField = NSTextField()
    let findBtn = NSButton(title: "Find", target: nil, action: nil)
    let prevBtn = NSButton(title: "Find Prev", target: nil, action: nil)
    let allBtn = NSButton(title: "Find All", target: nil, action: nil)
    let replaceBtn = NSButton(title: "Replace", target: nil, action: nil)
    let replaceAllBtn = NSButton(title: "Replace All", target: nil, action: nil)
    private var bg = NSColor.black
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let tips = ["Regular expression", "Case sensitive", "Whole word"]
        for (i, b) in [regexBtn, caseBtn, wordBtn].enumerated() {
            b.setButtonType(.pushOnPushOff)
            b.bezelStyle = .recessed
            b.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
            b.toolTip = tips[i]
            b.target = self
            b.action = #selector(optionChanged)
            addSubview(b)
        }
        let actions: [(NSButton, Selector)] = [(findBtn, #selector(next)), (prevBtn, #selector(prev)), (allBtn, #selector(all)),
                                                (replaceBtn, #selector(replaceOne)), (replaceAllBtn, #selector(replaceEvery))]
        for (b, a) in actions {
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = .systemFont(ofSize: 11)
            b.target = self
            b.action = a
            addSubview(b)
        }
        for f in [findField, replaceField] {
            f.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            f.delegate = self
            f.cell?.isScrollable = true
            f.cell?.wraps = false
            f.bezelStyle = .roundedBezel
            addSubview(f)
        }
        replaceField.placeholderString = "Replace with"
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    var height: CGFloat { isHidden ? 0 : (mode == .replace ? 70 : 38) }
    var query: String { findField.stringValue }
    var replacement: String { replaceField.stringValue }
    var options: FindOptions {
        FindOptions(caseSensitive: caseBtn.state == .on, regex: regexBtn.state == .on, wholeWord: wordBtn.state == .on)
    }

    func applyChrome(_ ch: Chrome) { bg = ch.statusBg; needsDisplay = true }

    func show(_ m: Mode, text: String?) {
        mode = m
        isHidden = false
        findField.placeholderString = m == .files ? "Find in project files" : "Find"
        findBtn.title = m == .files ? "Search" : "Find"
        if let t = text, !t.isEmpty { findField.stringValue = t }
        replaceField.isHidden = m != .replace
        replaceBtn.isHidden = m != .replace
        replaceAllBtn.isHidden = m != .replace
        prevBtn.isHidden = m == .files
        allBtn.isHidden = m == .files
        findField.nextKeyView = m == .replace ? replaceField : nil
        replaceField.nextKeyView = findField
        superview?.needsLayout = true
        needsLayout = true
        window?.makeFirstResponder(findField)
        findField.currentEditor()?.selectAll(nil)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 10
        for b in [regexBtn, caseBtn, wordBtn] {
            b.frame = NSRect(x: x, y: 8, width: 30, height: 22)
            x += 34
        }
        let rightW: CGFloat = mode == .files ? 84 : 250
        findField.frame = NSRect(x: x + 4, y: 8, width: max(60, bounds.width - x - rightW - 16), height: 22)
        var bx = findField.frame.maxX + 8
        for b in [findBtn, prevBtn, allBtn] where !b.isHidden {
            b.frame = NSRect(x: bx, y: 7, width: 76, height: 24)
            bx += 80
        }
        replaceField.frame = NSRect(x: findField.frame.minX, y: 40, width: findField.frame.width, height: 22)
        replaceBtn.frame = NSRect(x: findField.frame.maxX + 8, y: 39, width: 76, height: 24)
        replaceAllBtn.frame = NSRect(x: findField.frame.maxX + 88, y: 39, width: 96, height: 24)
    }

    override func draw(_ dirtyRect: NSRect) { bg.setFill(); bounds.fill() }

    @objc private func optionChanged() { controller?.findChanged() }
    @objc private func next() { mode == .files ? controller?.findInFiles() : controller?.findNext(backward: false) }
    @objc private func prev() { controller?.findNext(backward: true) }
    @objc private func all() { controller?.findAll() }
    @objc private func replaceOne() { controller?.replaceOne() }
    @objc private func replaceEvery() { controller?.replaceAll() }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === findField { controller?.findChanged() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch NSStringFromSelector(sel) {
        case "insertNewline:":
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if control === replaceField { controller?.replaceOne() }
            else if mode == .files { controller?.findInFiles() }
            else { controller?.findNext(backward: flags.contains(.shift)) }
        case "insertNewlineIgnoringFieldEditor:": controller?.findAll()
        case "cancelOperation:": controller?.closeFind()
        default: return false
        }
        return true
    }
}
