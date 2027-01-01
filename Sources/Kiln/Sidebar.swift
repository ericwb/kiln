import AppKit
import KilnCore

final class FileNode: NSObject {
    let url: URL
    let isDir: Bool
    var children: [FileNode]?
    init(_ url: URL, isDir: Bool) { self.url = url; self.isDir = isDir }
}

private final class SidebarRowView: NSTableRowView {
    var selColor = NSColor.gray
    override func drawSelection(in dirtyRect: NSRect) {
        selColor.setFill()
        bounds.fill()
    }
    override var isEmphasized: Bool { get { false } set {} }
}

/// Folder tree on the left.
final class SidebarView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    weak var controller: MainController?
    let outline = NSOutlineView()
    let scroll = NSScrollView()
    let header = NSTextField(labelWithString: "FOLDERS")
    private(set) var roots: [FileNode] = []
    private var chrome = Chrome.make(dark: true)
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        col.resizingMask = .autoresizingMask
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.rowHeight = 22
        outline.indentationPerLevel = 14
        outline.style = .plain
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.focusRingType = .none
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.doubleAction = #selector(doubleClicked)
        outline.refusesFirstResponder = true
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        header.font = .systemFont(ofSize: 10.5, weight: .semibold)
        addSubview(header)
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 12, y: 9, width: bounds.width - 20, height: 14)
        scroll.frame = NSRect(x: 0, y: 28, width: bounds.width, height: max(0, bounds.height - 28))
    }

    override func draw(_ dirtyRect: NSRect) {
        chrome.sidebarBg.setFill()
        bounds.fill()
    }

    func applyChrome(_ ch: Chrome) {
        chrome = ch
        outline.backgroundColor = ch.sidebarBg
        header.textColor = ch.sidebarHeader
        outline.reloadData()
        restoreExpansion(Set(roots.map { $0.url.path }))
        needsDisplay = true
    }

    // MARK: Data

    private func loadChildren(_ node: FileNode) {
        let items = (try? FileManager.default.contentsOfDirectory(at: node.url, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? []
        node.children = items.compactMap { u -> FileNode? in
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if controller?.isExcluded(u.lastPathComponent, isDir: isDir) == true { return nil }
            return FileNode(u, isDir: isDir)
        }.sorted { a, b in
            a.isDir != b.isDir ? a.isDir : a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }
    }

    private func expandedPaths() -> Set<String> {
        var out = Set<String>()
        for row in 0..<outline.numberOfRows {
            if let n = outline.item(atRow: row) as? FileNode, outline.isItemExpanded(n) { out.insert(n.url.path) }
        }
        return out
    }

    private func restoreExpansion(_ paths: Set<String>) {
        var row = 0
        while row < outline.numberOfRows {
            if let n = outline.item(atRow: row) as? FileNode, n.isDir, paths.contains(n.url.path) { outline.expandItem(n) }
            row += 1
        }
    }

    func setFolders(_ urls: [URL]) {
        var expanded = expandedPaths()
        for u in urls where !roots.contains(where: { $0.url == u }) { expanded.insert(u.path) }
        roots = urls.map { FileNode($0, isDir: true) }
        outline.reloadData()
        restoreExpansion(expanded)
    }

    func refresh() {
        let expanded = expandedPaths()
        roots = roots.map { FileNode($0.url, isDir: true) }
        outline.reloadData()
        restoreExpansion(expanded)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = item as? FileNode else { return roots.count }
        if n.children == nil { loadChildren(n) }
        return n.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let n = item as? FileNode else { return roots[index] }
        return n.children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? FileNode)?.isDir ?? false }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let v = SidebarRowView()
        v.selColor = chrome.sidebarSel
        return v
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? FileNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        var cell = outlineView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView
        if cell == nil {
            let c = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
            c.identifier = id
            let iv = NSImageView(frame: NSRect(x: 0, y: 3, width: 16, height: 16))
            let tf = NSTextField(labelWithString: "")
            tf.frame = NSRect(x: 21, y: 2, width: 176, height: 17)
            tf.autoresizingMask = [.width]
            tf.lineBreakMode = .byTruncatingMiddle
            tf.font = .systemFont(ofSize: 12)
            c.addSubview(iv)
            c.addSubview(tf)
            c.imageView = iv
            c.textField = tf
            cell = c
        }
        cell!.textField?.stringValue = n.url.lastPathComponent
        cell!.textField?.textColor = chrome.sidebarText
        let img = NSImage(systemSymbolName: n.isDir ? "folder.fill" : "doc", accessibilityDescription: nil)
        cell!.imageView?.image = img?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        cell!.imageView?.contentTintColor = chrome.sidebarText.withAlphaComponent(n.isDir ? 0.7 : 0.45)
        return cell
    }

    // MARK: Actions

    private var clickedNode: FileNode? {
        outline.clickedRow >= 0 ? outline.item(atRow: outline.clickedRow) as? FileNode : nil
    }

    @objc private func clicked() {
        guard let n = clickedNode else { return }
        if n.isDir {
            if outline.isItemExpanded(n) { outline.collapseItem(n) } else { outline.expandItem(n) }
        } else {
            controller?.open(n.url, transient: true)
        }
    }

    @objc private func doubleClicked() {
        guard let n = clickedNode, !n.isDir else { return }
        controller?.open(n.url)
    }

    private func prompt(_ title: String, _ initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 22))
        tf.stringValue = initial
        alert.accessoryView = tf
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = tf
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let s = tf.stringValue.trimmingCharacters(in: .whitespaces)
        return s.isEmpty || s.contains("/") ? nil : s
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let n = clickedNode, let c = controller else { return }
        let dir = n.isDir ? n.url : n.url.deletingLastPathComponent()
        let fm = FileManager.default
        func fail(_ e: Error) { c.status.flash(e.localizedDescription) }
        menu.addItem(ClosureMenuItem(title: "New File…") { [weak self] in
            guard let name = self?.prompt("New file name", "") else { return }
            let u = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: u.path) { fm.createFile(atPath: u.path, contents: Data()) }
            self?.refresh()
            c.open(u)
        })
        menu.addItem(ClosureMenuItem(title: "New Folder…") { [weak self] in
            guard let name = self?.prompt("New folder name", "") else { return }
            do { try fm.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: false) } catch { fail(error) }
            self?.refresh()
        })
        let isRoot = roots.contains { $0 === n }
        if !isRoot {
            menu.addItem(ClosureMenuItem(title: "Rename…") { [weak self] in
                guard let name = self?.prompt("Rename", n.url.lastPathComponent) else { return }
                let dest = n.url.deletingLastPathComponent().appendingPathComponent(name)
                do {
                    try fm.moveItem(at: n.url, to: dest)
                    c.fileMoved(from: n.url, to: dest)
                } catch { fail(error) }
                self?.refresh()
            })
            menu.addItem(ClosureMenuItem(title: "Move to Trash") { [weak self] in
                do { try fm.trashItem(at: n.url, resultingItemURL: nil) } catch { fail(error) }
                self?.refresh()
            })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([n.url]) })
        menu.addItem(ClosureMenuItem(title: "Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(n.url.path, forType: .string)
        })
        if isRoot {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "Remove Folder from Project") { c.removeFolder(n.url) })
        }
    }
}
