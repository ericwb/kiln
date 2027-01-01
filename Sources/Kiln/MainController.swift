import AppKit
import KilnCore

struct Command {
    let id: String
    let title: String
    let keys: [String]
    let menu: String
    let editor: Bool
    let run: () -> Void
}

private struct SessionTab: Codable {
    var path: String?
    var name: String?
    var content: String?
    var line = 0
    var col = 0
    var scrollY = 0.0
    var syntax: String?
}

private struct Session: Codable {
    var folders: [String] = []
    var tabs: [SessionTab] = []
    var active = 0
    var sidebar = true
    var minimap = true
    var tabsVisible = true
    var statusVisible = true
    var sidebarWidth = 230.0
}

@MainActor
final class MainController: NSObject, NSWindowDelegate, NSSplitViewDelegate {
    let window: NSWindow
    let supportDir: URL
    var prefsURL: URL { supportDir.appendingPathComponent("Preferences.json") }
    private var sessionURL: URL { supportDir.appendingPathComponent("Session.json") }

    private(set) var settings = Settings()
    private(set) var scheme = ColorScheme.monokai()
    private(set) var chrome = Chrome.make(dark: true)
    private(set) var docs: [Document] = []
    private(set) var active = -1
    private(set) var folders: [URL] = []
    private var closed: [URL] = []
    private var untitledCount = 0

    let root = LayoutView()
    let right = LayoutView()
    let split = NSSplitView()
    let sidebar = SidebarView()
    let tabBar = TabBarView()
    let pane = EditorPane()
    let findBar = FindBarView()
    let status = StatusBarView()
    let palette = PaletteView()

    private var showSidebar = true
    private var showTabs = true
    private var showStatus = true
    private var sidebarWidth: CGFloat = 230

    private(set) var commands: [Command] = []
    private var keyMap: [String: Command] = [:]
    private var chordPrefixes = Set<String>()
    private var pendingChord: String?

    private var fileIndex: [(rel: String, url: URL)] = []
    private var indexGeneration = 0
    private var findOrigin: Pos?
    private var appearanceObserver: NSKeyValueObservation?

    var doc: Document? { active >= 0 && active < docs.count ? docs[active] : nil }

    // MARK: Setup

    override init() {
        if let dir = ProcessInfo.processInfo.environment["KILN_SUPPORT_DIR"] {
            supportDir = URL(fileURLWithPath: dir)
        } else {
            supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kiln")
        }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 480, height: 300)
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("KilnMainWindow")

        for v in [sidebar, tabBar, pane, findBar, status, palette] as [NSView] { v.autoresizingMask = [] }
        sidebar.controller = self; tabBar.controller = self; pane.controller = self
        findBar.controller = self; status.controller = self; palette.controller = self

        right.addSubview(pane); right.addSubview(tabBar); right.addSubview(findBar)
        right.onLayout = { [unowned self] b in
            let th: CGFloat = self.showTabs ? TabBarView.height : 0
            let fh = self.findBar.height
            self.tabBar.isHidden = !self.showTabs
            self.tabBar.frame = NSRect(x: 0, y: 0, width: b.width, height: th)
            self.findBar.frame = NSRect(x: 0, y: b.height - fh, width: b.width, height: fh)
            self.pane.frame = NSRect(x: 0, y: th, width: b.width, height: max(0, b.height - th - fh))
        }
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.addArrangedSubview(sidebar)
        split.addArrangedSubview(right)
        root.addSubview(split); root.addSubview(status); root.addSubview(palette)
        root.onLayout = { [unowned self] b in
            let sh: CGFloat = self.showStatus ? StatusBarView.height : 0
            self.status.isHidden = !self.showStatus
            self.status.frame = NSRect(x: 0, y: b.height - sh, width: b.width, height: sh)
            self.split.frame = NSRect(x: 0, y: 0, width: b.width, height: b.height - sh)
            let pw = min(640, b.width - 40)
            self.palette.frame = NSRect(x: (b.width - pw) / 2, y: 6, width: pw, height: self.palette.preferredHeight)
        }
        window.contentView = root

        loadSettings()
        buildCommands()
        restoreSession()
        applySettings()
        appearanceObserver = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applySettings() }
        }
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool { view !== sidebar }
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { 120 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { max(160, splitView.bounds.width - 300) }
    func splitViewDidResizeSubviews(_ notification: Notification) {
        if !sidebar.isHidden && sidebar.frame.width > 1 { sidebarWidth = sidebar.frame.width }
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        applySidebar()
        if docs.isEmpty { newFile() } else { select(max(0, min(active, docs.count - 1))) }
    }

    private func applySidebar() {
        let visible = showSidebar && !folders.isEmpty
        sidebar.isHidden = !visible
        split.adjustSubviews()
        if visible { split.setPosition(sidebarWidth, ofDividerAt: 0) }
    }

    // MARK: Settings

    private func loadSettings() {
        if FileManager.default.fileExists(atPath: prefsURL.path) {
            // Never overwrite an existing file: on a syntax error keep the settings already in effect.
            if let s = Settings.load(path: prefsURL.path) {
                settings = s
            } else {
                status.flash("Preferences.json has a syntax error — keeping previous settings")
            }
        } else {
            // First launch: start from the user's Sublime Text preferences when present.
            let st = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sublime Text/Packages/User")
            settings = Settings(Settings.importSublime(userDir: st.path))
            try? settings.serialized().write(to: prefsURL)
        }
    }

    private var darkChrome: Bool {
        let t = settings.string("theme").lowercased()
        if t.contains("adaptive") { return scheme.isDark }
        if t.contains("dark") { return true }
        if t == "auto" || t.isEmpty { return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
        return false
    }

    func applySettings() {
        let path = (settings.string("color_scheme") as NSString).expandingTildeInPath
        scheme = (path.isEmpty ? nil : ColorScheme.load(path: path)) ?? ColorScheme.monokai()
        chrome = Chrome.make(dark: darkChrome)
        let e = pane.editor
        e.setScheme(scheme)
        e.setFont(name: settings.string("font_face"), size: CGFloat(settings.double("font_size")))
        e.whitespaceMode = settings.drawWhitespace
        e.rulers = settings.ints("rulers")
        e.highlightLine = settings.bool("highlight_line")
        e.scrollPastEnd = settings.bool("scroll_past_end")
        pane.showLineNumbers = settings.bool("line_numbers")
        for d in docs {
            d.buffer.autoIndent = settings.bool("auto_indent")
            d.buffer.autoPair = settings.bool("auto_match_enabled")
        }
        window.appearance = NSAppearance(named: chrome.dark ? .darkAqua : .aqua)
        window.backgroundColor = NSColor(rgba: scheme.background)
        root.background = NSColor(rgba: scheme.background)
        sidebar.applyChrome(chrome)
        findBar.applyChrome(chrome)
        palette.applyChrome(chrome)
        pane.applyAppearance()
        tabBar.needsDisplay = true
        status.needsDisplay = true
        updateUI()
    }

    private func saveSettings() { try? settings.serialized().write(to: prefsURL) }

    private func zoom(_ delta: Double?) {
        let size = delta.map { max(6, min(72, settings.double("font_size") + $0)) } ?? 12
        settings.set("font_size", size == size.rounded() ? Int(size) : size)
        saveSettings()
        applySettings()
        if let d = docs.first(where: { $0.url?.path == prefsURL.path }), !d.isDirty { reload(d) }
    }

    func isExcluded(_ name: String, isDir: Bool) -> Bool {
        if isDir { return settings.strings("folder_exclude_patterns").contains(name) }
        return MainController.fileExcluded(name, settings.strings("file_exclude_patterns"))
    }

    nonisolated static func fileExcluded(_ name: String, _ patterns: [String]) -> Bool {
        for p in patterns {
            if p.hasPrefix("*") { if name.hasSuffix(String(p.dropFirst())) { return true } } else if p == name { return true }
        }
        return false
    }

    // MARK: Documents

    func newFile() {
        let d = Document()
        untitledCount += 1
        d.untitledName = "untitled"
        d.configure(settings, detect: false)
        docs.insert(d, at: active + 1)
        select(active + 1)
    }

    private func isPristine(_ d: Document) -> Bool {
        d.url == nil && !d.scratch && !d.buffer.isDirty && d.buffer.lines.count == 1 && d.buffer.lines[0].isEmpty
    }

    func open(_ rawURL: URL, transient: Bool = false, line: Int? = nil) {
        let url = rawURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            status.flash("No such file: \(url.path)")
            return
        }
        if isDir.boolValue { addFolder(url); return }
        if let i = docs.firstIndex(where: { $0.url == url }) {
            if !transient { docs[i].transient = false }
            select(i)
        } else {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                status.flash("Unable to read \(url.lastPathComponent)")
                return
            }
            if data.prefix(8192).contains(0) && !(data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])) {
                status.flash("\(url.lastPathComponent) is a binary file")
                return
            }
            let d = Document()
            d.url = url
            d.buffer.load(data)
            d.mtime = Document.modificationDate(url)
            d.configure(settings)
            d.detectLanguage(settings)
            d.measure()
            d.transient = transient
            if let i = docs.firstIndex(where: { transient && $0.transient }) ?? (docs.count == 1 && isPristine(docs[0]) ? 0 : nil) {
                docs[i] = d
                select(i)
            } else {
                docs.insert(d, at: active + 1)
                select(active + 1)
            }
        }
        if let line { gotoLine(line) }
    }

    func select(_ i: Int) {
        guard i >= 0, i < docs.count else { return }
        active = i
        pane.isHidden = false
        pane.setDocument(docs[i])
        if palette.isHidden && findBar.isHidden { focusEditor() }
        if !findBar.isHidden { findChanged(jump: false) }
        updateUI()
    }

    func focusEditor() {
        if doc != nil { window.makeFirstResponder(pane.editor) }
    }

    private func confirmClose(_ d: Document) -> Bool {
        guard d.isDirty else { return true }
        if let i = docs.firstIndex(where: { $0 === d }) { select(i) }
        let alert = NSAlert()
        alert.messageText = "Save changes to \(d.displayName)?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(d)
        case .alertSecondButtonReturn: return false
        default: return true
        }
    }

    func closeTab(_ i: Int) {
        guard i >= 0, i < docs.count else { return }
        let d = docs[i]
        guard confirmClose(d) else { return }
        guard let idx = docs.firstIndex(where: { $0 === d }) else { return }
        if let u = d.url { closed.append(u) }
        docs.remove(at: idx)
        if docs.isEmpty {
            active = -1
            pane.isHidden = true
            window.makeFirstResponder(nil)
            updateUI()
        } else if idx == active {
            select(min(idx, docs.count - 1))
        } else {
            if idx < active { active -= 1 }
            updateUI()
        }
    }

    func closeDocs(_ list: [Document]) {
        for d in list {
            if let i = docs.firstIndex(where: { $0 === d }) { closeTab(i) }
        }
    }

    @discardableResult
    func save(_ d: Document, saveAs: Bool = false) -> Bool {
        if d.scratch && !saveAs { return true }
        if d.url == nil || saveAs {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = d.url?.lastPathComponent ?? d.untitledName
            panel.directoryURL = d.url?.deletingLastPathComponent() ?? folders.first
            guard panel.runModal() == .OK, let u = panel.url else { return false }
            d.url = u.standardizedFileURL
            d.scratch = false
            d.detectLanguage(settings)
        }
        guard let url = d.url else { return false }
        if settings.trimOnSave { d.buffer.trimTrailingWhitespace() }
        if settings.bool("ensure_newline_at_eof_on_save") { d.buffer.ensureFinalNewline() }
        let target = url.resolvingSymlinksInPath()
        let perms = (try? FileManager.default.attributesOfItem(atPath: target.path))?[.posixPermissions]
        do {
            try d.buffer.dataForSave().write(to: target, options: .atomic)
            if let p = perms { try? FileManager.default.setAttributes([.posixPermissions: p], ofItemAtPath: target.path) }
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
            return false
        }
        d.buffer.markSaved()
        d.transient = false
        d.mtime = Document.modificationDate(url)
        if url.path == prefsURL.path { loadSettings(); applySettings() }
        if d === doc { pane.editor.changed(reveal: false) }
        sidebar.refresh()
        updateUI()
        return true
    }

    private func reload(_ d: Document) {
        guard let url = d.url, let data = try? Data(contentsOf: url) else { return }
        let sels = d.buffer.selections
        if d === doc { d.scrollY = pane.scroll.contentView.bounds.minY }
        d.buffer.load(data)
        d.buffer.setSelections(sels)
        d.measure()
        d.mtime = Document.modificationDate(url)
        if d === doc { pane.setDocument(d) }
    }

    func fileMoved(from: URL, to: URL) {
        for d in docs where d.url == from.standardizedFileURL {
            d.url = to.standardizedFileURL
            d.detectLanguage(settings)
        }
        updateUI()
    }

    func appBecameActive() {
        for d in docs {
            guard let u = d.url, let m = Document.modificationDate(u), let old = d.mtime, m > old else { continue }
            if d.isDirty {
                d.mtime = m
                status.flash("\(d.displayName) changed on disk")
            } else {
                reload(d)
            }
        }
        if !folders.isEmpty { sidebar.refresh(); reindex() }
        updateUI()
    }

    func setSyntax(_ l: Language) {
        guard let d = doc else { return }
        d.setLanguage(l)
        pane.editor.needsDisplay = true
        pane.minimap.needsDisplay = true
        updateUI()
    }

    // MARK: Folders

    func addFolder(_ url: URL) {
        if !folders.contains(url) { folders.append(url) }
        showSidebar = true
        sidebar.setFolders(folders)
        applySidebar()
        reindex()
        updateUI()
    }

    func removeFolder(_ url: URL) {
        folders.removeAll { $0 == url }
        sidebar.setFolders(folders)
        applySidebar()
        reindex()
        updateUI()
    }

    private func reindex() {
        indexGeneration += 1
        let gen = indexGeneration
        let roots = folders
        let exDirs = Set(settings.strings("folder_exclude_patterns"))
        let exFiles = settings.strings("file_exclude_patterns")
        DispatchQueue.global(qos: .utility).async {
            var out: [(String, URL)] = []
            outer: for root in roots {
                let prefix = root.path.count + 1
                guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { continue }
                for case let u as URL in en {
                    let name = u.lastPathComponent
                    if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false {
                        if exDirs.contains(name) { en.skipDescendants() }
                        continue
                    }
                    if MainController.fileExcluded(name, exFiles) { continue }
                    let rel = String(u.path.dropFirst(prefix))
                    out.append((roots.count > 1 ? root.lastPathComponent + "/" + rel : rel, u))
                    if out.count >= 200_000 { break outer }
                }
            }
            DispatchQueue.main.async {
                if gen == self.indexGeneration {
                    self.fileIndex = out
                    self.palette.refresh()
                }
            }
        }
    }

    // MARK: UI state

    /// Called by the editor after every edit or selection change.
    func editorChanged() { updateUI() }

    private func updateUI() {
        tabBar.needsDisplay = true
        guard let d = doc else {
            window.title = "Kiln"
            window.representedURL = nil
            window.isDocumentEdited = false
            status.text = ""
            status.update(indent: "", syntax: "", info: "")
            return
        }
        var title = d.displayName
        if let u = d.url, settings.bool("show_full_path") { title = (u.path as NSString).abbreviatingWithTildeInPath }
        if let f = folders.first { title += " — " + f.lastPathComponent }
        window.title = title
        window.representedURL = d.url
        window.isDocumentEdited = d.isDirty

        let buf = d.buffer
        let sels = buf.selections
        var text: String
        if sels.count > 1 {
            text = "\(sels.count) selection regions"
        } else if sels[0].isEmpty {
            text = "Line \(sels[0].head.line + 1), Column \(sels[0].head.col + 1)"
        } else {
            let s = sels[0]
            let lineCount = s.end.line - s.start.line + 1
            if lineCount > 20_000 {
                text = "\(lineCount) lines selected"
            } else {
                let n = buf.text(s.start, s.end).count
                text = lineCount > 1 ? "\(lineCount) lines, \(n) characters selected" : "\(n) characters selected"
            }
        }
        if let p = pendingChord { text = "\(Self.pretty(p)) …   " + text }
        status.text = text
        let eol = buf.lineEnding == "\r\n" ? "CRLF" : "LF"
        status.update(indent: buf.useSpaces ? "Spaces: \(buf.tabSize)" : "Tab Size: \(buf.tabSize)",
                      syntax: d.language.name, info: "\(buf.encoding.rawValue)   \(eol)")
    }

    func gotoLine(_ n: Int, col: Int = 0) {
        guard let d = doc else { return }
        let l = max(0, min(d.buffer.lines.count - 1, n - 1))
        d.buffer.setSelections([Sel(Pos(l, col))])
        pane.editor.changed(center: true)
    }

    /// Escape pressed in the editor. Returns true if it dismissed a panel.
    func escape() -> Bool {
        if !palette.isHidden { palette.close(); return true }
        if !findBar.isHidden { closeFind(); return true }
        return false
    }

    // MARK: Find

    private func showFind(_ mode: FindBarView.Mode) {
        var text: String? = nil
        if let d = doc {
            let s = d.buffer.selections[0]
            if !s.isEmpty && s.start.line == s.end.line { text = d.buffer.text(s.start, s.end) }
            findOrigin = s.start
        }
        findBar.show(mode, text: text)
        right.needsLayout = true
        findChanged(jump: false)
    }

    func closeFind() {
        findBar.isHidden = true
        pane.editor.findRegex = nil
        right.needsLayout = true
        focusEditor()
    }

    private var findRegex: Query? { TextBuffer.makeQuery(findBar.query, findBar.options) }

    func findChanged(jump: Bool = true) {
        let re = findBar.mode == .files ? nil : findRegex
        pane.editor.findRegex = re
        guard jump, let d = doc, let re, let origin = findOrigin else { return }
        if let m = d.buffer.findNext(re, from: d.buffer.clamp(origin)) {
            d.buffer.setSelections([Sel(anchor: m.start, head: m.end)])
            pane.editor.changed(center: true)
        }
    }

    func findNext(backward: Bool) {
        guard let d = doc, let re = findRegex else { return }
        pane.editor.findRegex = findBar.isHidden ? nil : re
        let s = backward ? d.buffer.selections.first! : d.buffer.selections.last!
        if let m = d.buffer.findNext(re, from: backward ? s.start : s.end, backward: backward) {
            d.buffer.setSelections([Sel(anchor: m.start, head: m.end)])
            findOrigin = m.start
            pane.editor.changed(center: true)
        } else {
            status.flash("Unable to find \(findBar.query)")
        }
    }

    func findAll() {
        guard let d = doc, let re = findRegex else { return }
        let all = d.buffer.findAll(re)
        guard !all.isEmpty else { status.flash("Unable to find \(findBar.query)"); return }
        d.buffer.setSelections(all.map { Sel(anchor: $0.start, head: $0.end) })
        closeFind()
        pane.editor.changed()
        status.flash("\(all.count) matches selected")
    }

    func replaceOne() {
        guard let d = doc, let re = findRegex else { return }
        if d.buffer.replaceSelection(re, with: findBar.replacement, regexMode: findBar.options.regex) { pane.editor.changed() }
        findNext(backward: false)
    }

    func replaceAll() {
        guard let d = doc, let re = findRegex else { return }
        let n = d.buffer.replaceAll(re, with: findBar.replacement, regexMode: findBar.options.regex)
        pane.editor.changed()
        status.flash("Replaced \(n) occurrence\(n == 1 ? "" : "s")")
    }

    func findInFiles() {
        let q = findBar.query
        guard let re = findRegex else { return }
        let targets = folders.isEmpty ? docs.compactMap { $0.url } : fileIndex.map { $0.url }
        guard !targets.isEmpty else { status.flash("No files to search"); return }
        status.flash("Searching \(targets.count) files…")
        DispatchQueue.global(qos: .userInitiated).async {
            var out = "Searching \(targets.count) files for \"\(q)\"\n"
            var matches = 0, files = 0
            for url in targets {
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count < 8_000_000,
                      !data.prefix(4096).contains(0), let text = String(data: data, encoding: .utf8) else { continue }
                var hits = ""
                var n = 0
                var lineNo = 0
                text.enumerateLines { line, _ in
                    lineNo += 1
                    if line.utf16.count < 2000, re.regex.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil {
                        hits += String(format: "%5d: ", lineNo) + line + "\n"
                        n += 1
                    }
                }
                if n > 0 {
                    out += "\n\(url.path):\n" + hits
                    matches += n
                    files += 1
                }
                if matches > 50_000 { break }
            }
            out += "\n\(matches) matching line\(matches == 1 ? "" : "s") across \(files) file\(files == 1 ? "" : "s")\n"
            DispatchQueue.main.async { self.showScratch("Find Results", out) }
        }
    }

    private func showScratch(_ name: String, _ text: String) {
        let d = docs.first(where: { $0.scratch && $0.untitledName == name }) ?? {
            let n = Document()
            n.scratch = true
            n.untitledName = name
            n.configure(settings, detect: false)
            docs.append(n)
            return n
        }()
        d.buffer.setText(text)
        d.measure()
        d.scrollY = 0
        closeFind()
        select(docs.firstIndex(where: { $0 === d })!)
        pane.editor.findRegex = findRegex
    }

    /// Double-click in find results: open the file and line under the cursor.
    func openFindResult(line: Int) -> Bool {
        guard let d = doc, d.scratch else { return false }
        let text = d.buffer.lines[line]
        guard let colon = text.firstIndex(of: ":"), let n = Int(text[..<colon].trimmingCharacters(in: .whitespaces)) else { return false }
        var l = line - 1
        while l >= 0 {
            let s = d.buffer.lines[l]
            if s.hasPrefix("/") && s.hasSuffix(":") {
                open(URL(fileURLWithPath: String(s.dropLast())), line: n)
                return true
            }
            l -= 1
        }
        return false
    }

    // MARK: Palettes

    private func fuzzyItems<T>(_ query: String, _ source: [T], text: (T) -> String, limit: Int = 60, make: (T, [Int]) -> PaletteItem) -> [PaletteItem] {
        let q = Array(query.lowercased().utf16).filter { $0 != 32 }
        if q.isEmpty { return source.prefix(limit).map { make($0, []) } }
        var scored: [(Int, Int, [Int])] = []
        for (i, s) in source.enumerated() {
            if let m = Fuzzy.match(q, text(s)) { scored.append((m.score, i, m.positions)) }
        }
        scored.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
        return scored.prefix(limit).map { make(source[$0.1], $0.2) }
    }

    private func showCommandPalette() {
        if !palette.isHidden { palette.close(); return }
        var entries: [(title: String, hint: String, run: () -> Void)] = commands.filter { $0.id != "-" }.map { c in
            (c.title, c.keys.first.map(Self.pretty) ?? "", c.run)
        }
        for l in Languages.all.sorted(by: { $0.name < $1.name }) {
            entries.append(("Set Syntax: \(l.name)", "", { [unowned self] in self.setSyntax(l) }))
        }
        palette.show(text: "", placeholder: "Command Palette") { [unowned self] q in
            self.fuzzyItems(q, entries, text: { $0.title }) { e, pos in
                PaletteItem(title: e.title, detail: e.hint, positions: pos, run: e.run)
            }
        }
    }

    private func showGoto(_ prefix: String) {
        if !palette.isHidden { palette.close(); return }
        palette.show(text: prefix, placeholder: "Goto Anything   (file name, :line, @symbol)") { [unowned self] q in self.gotoItems(q) }
    }

    private func gotoItems(_ q: String) -> [PaletteItem] {
        var filePart = q
        var op: Character? = nil
        var arg = ""
        if let i = q.firstIndex(where: { $0 == ":" || $0 == "@" }) {
            filePart = String(q[..<i])
            op = q[i]
            arg = String(q[q.index(after: i)...])
        }
        let lineArg = Int(arg.trimmingCharacters(in: .whitespaces))
        if filePart.trimmingCharacters(in: .whitespaces).isEmpty, let op, let d = doc {
            if op == ":" {
                guard let n = lineArg else { return [] }
                return [PaletteItem(title: "Go to line \(n)", detail: d.displayName) { [unowned self] in self.gotoLine(n) }]
            }
            let syms = Highlighter.symbols(d.language, d.buffer.lines)
            return fuzzyItems(arg, syms, text: { $0.name }, limit: 200) { s, pos in
                PaletteItem(title: s.name, detail: "line \(s.line + 1)", positions: pos) { [unowned self] in self.gotoLine(s.line + 1) }
            }
        }
        var source: [(rel: String, url: URL?, doc: Document?)] = []
        var seen = Set<URL>()
        for d in docs where d !== doc {
            source.append((d.url.map { rel(for: $0) } ?? d.displayName, d.url, d))
            if let u = d.url { seen.insert(u) }
        }
        for f in fileIndex where !seen.contains(f.url) { source.append((f.rel, f.url, nil)) }
        return fuzzyItems(filePart, source, text: { $0.rel }) { s, pos in
            let name = (s.rel as NSString).lastPathComponent
            let dir = (s.rel as NSString).deletingLastPathComponent
            let offset = s.rel.utf16.count - name.utf16.count
            return PaletteItem(title: name, detail: dir, positions: pos.filter { $0 >= offset }.map { $0 - offset }) { [unowned self] in
                if let u = s.url { self.open(u) } else if let d = s.doc, let i = self.docs.firstIndex(where: { $0 === d }) { self.select(i) }
                if op == ":", let n = lineArg { self.gotoLine(n) }
            }
        }
    }

    private func rel(for url: URL) -> String {
        for f in folders where url.path.hasPrefix(f.path + "/") { return String(url.path.dropFirst(f.path.count + 1)) }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: Commands and key bindings

    private static let modOrder = ["ctrl", "alt", "shift", "cmd"]

    private static func canon(_ spec: String) -> String {
        spec.split(separator: " ").map { stroke -> String in
            var parts = stroke.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
            var key = parts.removeLast()
            if key.isEmpty { key = "+"; if parts.last == "" { parts.removeLast() } }
            return (modOrder.filter { parts.contains($0) } + [key]).joined(separator: "+")
        }.joined(separator: " ")
    }

    static func pretty(_ spec: String) -> String {
        let sym = ["ctrl": "⌃", "alt": "⌥", "shift": "⇧", "cmd": "⌘", "enter": "↩", "up": "↑", "down": "↓", "left": "←", "right": "→",
                   "escape": "⎋", "backspace": "⌫", "tab": "⇥"]
        return canon(spec).split(separator: " ").map { stroke in
            stroke.split(separator: "+", omittingEmptySubsequences: false).map { sym[String($0)] ?? $0.uppercased() }.joined()
        }.joined(separator: " ")
    }

    private static func stroke(_ e: NSEvent) -> String {
        let f = e.modifierFlags
        var parts: [String] = []
        if f.contains(.control) { parts.append("ctrl") }
        if f.contains(.option) { parts.append("alt") }
        if f.contains(.shift) { parts.append("shift") }
        if f.contains(.command) { parts.append("cmd") }
        let key: String
        switch e.keyCode {
        case 36, 76: key = "enter"
        case 48: key = "tab"
        case 49: key = "space"
        case 51: key = "backspace"
        case 53: key = "escape"
        case 117: key = "delete"
        case 123: key = "left"
        case 124: key = "right"
        case 125: key = "down"
        case 126: key = "up"
        case 116: key = "pageup"
        case 121: key = "pagedown"
        case 122: key = "f1"
        case 120: key = "f2"
        case 99: key = "f3"
        case 118: key = "f4"
        case 96: key = "f5"
        case 97: key = "f6"
        case 98: key = "f7"
        case 100: key = "f8"
        case 101: key = "f9"
        case 109: key = "f10"
        case 103: key = "f11"
        case 111: key = "f12"
        default: key = (e.characters(byApplyingModifiers: []) ?? e.charactersIgnoringModifiers ?? "").lowercased()
        }
        return (parts + [key]).joined(separator: "+")
    }

    /// Central key dispatcher, called from the app's local event monitor.
    func handleKey(_ e: NSEvent) -> Bool {
        guard e.window === window else { return false }
        let s = Self.stroke(e)
        if let p = pendingChord {
            pendingChord = nil
            if let c = keyMap[p + " " + s] { c.run() }
            updateUI()
            return true
        }
        let f = e.modifierFlags
        guard f.contains(.command) || f.contains(.control) || (s.hasPrefix("f") && s.count > 1 && s.count <= 3) else { return false }
        if chordPrefixes.contains(s) {
            pendingChord = s
            updateUI()
            return true
        }
        guard let c = keyMap[s] else { return false }
        if c.editor && window.firstResponder !== pane.editor { return false }
        c.run()
        return true
    }

    func runCommand(_ id: String) {
        guard let c = commands.first(where: { $0.id == id }) else { return }
        if c.editor && doc == nil { return }
        c.run()
    }

    private func buildCommands() {
        var list: [Command] = []
        func add(_ menu: String, _ id: String, _ title: String, _ keys: [String] = [], editor: Bool = false, _ run: @escaping () -> Void) {
            list.append(Command(id: id, title: title, keys: keys.map(Self.canon), menu: menu, editor: editor, run: run))
        }
        func sep(_ menu: String) { list.append(Command(id: "-", title: "", keys: [], menu: menu, editor: false, run: {})) }
        func ed(_ menu: String, _ id: String, _ title: String, _ keys: [String] = [], _ f: @escaping (TextBuffer) -> Void) {
            add(menu, id, title, keys, editor: true) { [unowned self] in
                guard let d = self.doc else { return }
                f(d.buffer)
                self.pane.editor.changed()
            }
        }

        // File
        add("File", "new_file", "New File", ["cmd+n"]) { [unowned self] in self.newFile() }
        add("File", "open", "Open…", ["cmd+o"]) { [unowned self] in
            let p = NSOpenPanel()
            p.canChooseFiles = true; p.canChooseDirectories = true; p.allowsMultipleSelection = true
            p.directoryURL = self.doc?.url?.deletingLastPathComponent() ?? self.folders.first
            if p.runModal() == .OK { p.urls.forEach { self.open($0) } }
        }
        add("File", "reopen_closed", "Reopen Closed File", ["cmd+shift+t"]) { [unowned self] in
            while let u = self.closed.popLast() {
                if FileManager.default.fileExists(atPath: u.path) { self.open(u); break }
            }
        }
        sep("File")
        add("File", "save", "Save", ["cmd+s"]) { [unowned self] in if let d = self.doc { self.save(d) } }
        add("File", "save_as", "Save As…", ["cmd+shift+s"]) { [unowned self] in if let d = self.doc { self.save(d, saveAs: true) } }
        add("File", "save_all", "Save All", ["cmd+alt+s"]) { [unowned self] in
            for d in self.docs where d.isDirty && d.url != nil { self.save(d) }
        }
        sep("File")
        add("File", "close_folders", "Close All Folders") { [unowned self] in
            self.folders = []
            self.sidebar.setFolders([])
            self.applySidebar()
            self.reindex()
            self.updateUI()
        }
        add("File", "close_tab", "Close File", ["cmd+w"]) { [unowned self] in
            if self.active >= 0 { self.closeTab(self.active) } else { self.window.performClose(nil) }
        }
        add("File", "close_all", "Close All Files") { [unowned self] in self.closeDocs(self.docs) }

        // Edit. Undo/redo are bound here as well as in the menu so they never depend on menu validation.
        add("", "undo", "Undo", ["cmd+z"], editor: true) { [unowned self] in self.pane.editor.undo(nil) }
        add("", "redo", "Redo", ["cmd+shift+z", "cmd+y"], editor: true) { [unowned self] in self.pane.editor.redo(nil) }
        add("", "select_all", "Select All", ["cmd+a"], editor: true) { [unowned self] in self.pane.editor.selectAll(nil) }
        ed("Edit", "indent", "Indent", ["cmd+]"]) { $0.indent() }
        ed("Edit", "unindent", "Unindent", ["cmd+["]) { $0.outdent() }
        ed("Edit", "swap_line_up", "Swap Line Up", ["ctrl+cmd+up"]) { $0.moveLines(up: true) }
        ed("Edit", "swap_line_down", "Swap Line Down", ["ctrl+cmd+down"]) { $0.moveLines(up: false) }
        ed("Edit", "duplicate_line", "Duplicate Line", ["cmd+shift+d"]) { $0.duplicate() }
        ed("Edit", "delete_line", "Delete Line", ["ctrl+shift+k"]) { $0.deleteLines() }
        ed("Edit", "join_lines", "Join Lines", ["cmd+j"]) { $0.joinLines() }
        ed("Edit", "insert_line_after", "Insert Line After", ["cmd+enter"]) { $0.insertLineAfter() }
        ed("Edit", "insert_line_before", "Insert Line Before", ["cmd+shift+enter"]) { $0.insertLineBefore() }
        sep("Edit")
        add("Edit", "toggle_comment", "Toggle Comment", ["cmd+/"], editor: true) { [unowned self] in
            guard let d = self.doc else { return }
            d.buffer.toggleComment(line: d.language.lineComments.first, block: d.language.block)
            self.pane.editor.changed()
        }
        ed("Edit", "upper_case", "Convert to Upper Case", ["cmd+k cmd+u"]) { $0.transformCase(upper: true) }
        ed("Edit", "lower_case", "Convert to Lower Case", ["cmd+k cmd+l"]) { $0.transformCase(upper: false) }
        ed("Edit", "delete_to_eol", "Delete to End of Line", ["cmd+k cmd+k"]) { $0.delete(.toLineEnd) }
        ed("Edit", "sort_lines", "Sort Lines", ["f5"]) { $0.sortLines() }
        ed("Edit", "trim_whitespace", "Trim Trailing White Space") { $0.trimTrailingWhitespace() }

        // Selection
        ed("Selection", "split_into_lines", "Split into Lines", ["cmd+shift+l"]) { $0.splitIntoLines() }
        ed("Selection", "add_previous_line", "Add Previous Line", ["ctrl+shift+up"]) { $0.addCursor(below: false) }
        ed("Selection", "add_next_line", "Add Next Line", ["ctrl+shift+down"]) { $0.addCursor(below: true) }
        ed("Selection", "single_selection", "Single Selection") { $0.singleSelection() }
        sep("Selection")
        ed("Selection", "expand_to_line", "Expand Selection to Line", ["cmd+l"]) { $0.selectLines() }
        ed("Selection", "expand_to_word", "Expand Selection to Word / Add Next Occurrence", ["cmd+d"]) { $0.selectNextOccurrence() }
        ed("Selection", "skip_occurrence", "Skip Occurrence", ["cmd+k cmd+d"]) { $0.selectNextOccurrence(skip: true) }
        ed("Selection", "select_all_occurrences", "Select All Occurrences", ["ctrl+cmd+g"]) { $0.selectAllOccurrences() }
        ed("Selection", "jump_to_bracket", "Jump to Matching Bracket", ["ctrl+m"]) { $0.jumpToBracket() }

        // Find
        add("Find", "find", "Find…", ["cmd+f"]) { [unowned self] in if self.doc != nil { self.showFind(.find) } }
        add("Find", "find_next", "Find Next", ["cmd+g"]) { [unowned self] in self.findNext(backward: false) }
        add("Find", "find_prev", "Find Previous", ["cmd+shift+g"]) { [unowned self] in self.findNext(backward: true) }
        add("Find", "replace", "Replace…", ["cmd+alt+f"]) { [unowned self] in if self.doc != nil { self.showFind(.replace) } }
        add("Find", "use_selection_for_find", "Use Selection for Find", ["cmd+e"], editor: true) { [unowned self] in
            guard let d = self.doc else { return }
            let s = d.buffer.selections[0]
            let r: Span = s.isEmpty ? d.buffer.wordRange(at: s.head) : (s.start, s.end)
            guard r.start.line == r.end.line else { return }
            self.findBar.findField.stringValue = d.buffer.text(r.start, r.end)
        }
        sep("Find")
        add("Find", "find_in_files", "Find in Files…", ["cmd+shift+f"]) { [unowned self] in self.showFind(.files) }

        // View
        add("View", "toggle_side_bar", "Toggle Side Bar", ["cmd+k cmd+b"]) { [unowned self] in
            self.showSidebar.toggle()
            self.applySidebar()
        }
        add("View", "toggle_minimap", "Toggle Minimap") { [unowned self] in self.pane.showMinimap.toggle() }
        add("View", "toggle_tabs", "Toggle Tabs") { [unowned self] in self.showTabs.toggle(); self.right.needsLayout = true }
        add("View", "toggle_status_bar", "Toggle Status Bar") { [unowned self] in self.showStatus.toggle(); self.root.needsLayout = true }
        sep("View")
        add("View", "increase_font_size", "Increase Font Size", ["cmd+=", "cmd+shift+="]) { [unowned self] in self.zoom(1) }
        add("View", "decrease_font_size", "Decrease Font Size", ["cmd+-"]) { [unowned self] in self.zoom(-1) }
        add("View", "reset_font_size", "Reset Font Size") { [unowned self] in self.zoom(nil) }

        // Goto
        add("Goto", "goto_anything", "Goto Anything…", ["cmd+p"]) { [unowned self] in self.showGoto("") }
        add("Goto", "goto_symbol", "Goto Symbol…", ["cmd+r"]) { [unowned self] in if self.doc != nil { self.showGoto("@") } }
        add("Goto", "goto_line", "Goto Line…", ["ctrl+g"]) { [unowned self] in if self.doc != nil { self.showGoto(":") } }
        sep("Goto")
        add("Goto", "next_tab", "Next File", ["cmd+shift+]", "cmd+alt+right"]) { [unowned self] in
            if !self.docs.isEmpty { self.select((self.active + 1) % self.docs.count) }
        }
        add("Goto", "prev_tab", "Previous File", ["cmd+shift+[", "cmd+alt+left"]) { [unowned self] in
            if !self.docs.isEmpty { self.select((self.active - 1 + self.docs.count) % self.docs.count) }
        }
        for n in 1...9 {
            add("", "tab_\(n)", "Switch to Tab \(n)", ["cmd+\(n)"]) { [unowned self] in self.select(n - 1) }
        }

        // Tools / preferences
        add("Tools", "command_palette", "Command Palette…", ["cmd+shift+p"]) { [unowned self] in self.showCommandPalette() }
        add("Tools", "reveal_in_finder", "Reveal in Finder") { [unowned self] in
            if let u = self.doc?.url { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
        add("Tools", "copy_path", "Copy File Path") { [unowned self] in
            guard let u = self.doc?.url else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(u.path, forType: .string)
        }
        add("App", "preferences", "Settings…", ["cmd+,"]) { [unowned self] in self.open(self.prefsURL) }

        commands = list
        for c in list {
            for k in c.keys {
                keyMap[k] = c
                let strokes = k.split(separator: " ")
                if strokes.count == 2 { chordPrefixes.insert(String(strokes[0])) }
            }
        }
    }

    // MARK: Session (hot exit)

    private func saveSession() {
        if let d = doc { d.scrollY = pane.scroll.contentView.bounds.minY }
        var s = Session()
        s.folders = folders.map { $0.path }
        s.active = active
        s.sidebar = showSidebar
        s.minimap = pane.showMinimap
        s.tabsVisible = showTabs
        s.statusVisible = showStatus
        s.sidebarWidth = Double(sidebarWidth)
        let hot = settings.bool("hot_exit")
        for d in docs where !d.scratch {
            if d.url == nil && !(hot && d.buffer.isDirty) { continue }
            var t = SessionTab()
            t.path = d.url?.path
            t.name = d.untitledName
            if hot && d.isDirty { t.content = d.buffer.text }
            t.line = d.buffer.selections[0].head.line
            t.col = d.buffer.selections[0].head.col
            t.scrollY = Double(d.scrollY)
            t.syntax = d.language.name
            s.tabs.append(t)
        }
        if let data = try? JSONEncoder().encode(s) { try? data.write(to: sessionURL, options: .atomic) }
    }

    private func restoreSession() {
        guard let data = try? Data(contentsOf: sessionURL), let s = try? JSONDecoder().decode(Session.self, from: data) else { return }
        showSidebar = s.sidebar
        pane.showMinimap = s.minimap
        showTabs = s.tabsVisible
        showStatus = s.statusVisible
        sidebarWidth = CGFloat(max(120, s.sidebarWidth))
        folders = s.folders.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        for t in s.tabs {
            let d = Document()
            if let p = t.path {
                let u = URL(fileURLWithPath: p)
                if let data = try? Data(contentsOf: u, options: .mappedIfSafe) {
                    d.buffer.load(data)
                    d.mtime = Document.modificationDate(u)
                } else if t.content == nil {
                    continue
                }
                d.url = u
            }
            d.untitledName = t.name ?? "untitled"
            if let c = t.content {
                d.buffer.setText(c)
                d.buffer.markDirty()
            }
            d.configure(settings)
            d.detectLanguage(settings)
            if let name = t.syntax, let l = Languages.named(name), l !== d.language { d.setLanguage(l) }
            d.measure()
            d.buffer.setSelections([Sel(Pos(t.line, t.col))])
            d.scrollY = CGFloat(t.scrollY)
            docs.append(d)
        }
        active = docs.isEmpty ? -1 : max(0, min(s.active, docs.count - 1))
        if !folders.isEmpty {
            sidebar.setFolders(folders)
            reindex()
        }
    }

    /// Returns false if the user cancelled quitting.
    func prepareToQuit() -> Bool {
        if !settings.bool("hot_exit") {
            for d in docs where d.isDirty {
                if !confirmClose(d) { return false }
            }
        }
        saveSession()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) { pane.editor.needsDisplay = true }
    func windowDidResignKey(_ notification: Notification) { pane.editor.needsDisplay = true }

    /// Renders the window contents to a PNG (used for automated visual checks).
    func snapshot(to path: String) {
        guard let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
