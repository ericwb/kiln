import AppKit
import KilnCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: MainController!
    private var monitor: Any?
    private var launched = false
    private var pendingURLs: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        controller = MainController()
        buildMenus()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            return self.controller.handleKey(e) ? nil : e
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        var skipNext = false
        for arg in CommandLine.arguments.dropFirst() {
            if skipNext { skipNext = false; continue }
            if arg.hasPrefix("-") { skipNext = arg.hasPrefix("-NS") || arg.hasPrefix("-Apple"); continue }
            pendingURLs.append(URL(fileURLWithPath: arg))
        }
        controller.show()
        launched = true
        pendingURLs.forEach { controller.open($0) }
        pendingURLs = []

        if let script = env["KILN_TEST"] {
            runScript(script.split(separator: ";").map(String.init))
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Automation hook for visual/regression checks, driven by the KILN_TEST environment
    /// variable: a `;`-separated list of steps such as `run:find;type:foo;wait:0.5;snap:/tmp/a.png;exit`.
    private func runScript(_ steps: [String]) {
        guard let step = steps.first else { return }
        let rest = Array(steps.dropFirst())
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        let responder = controller.window.firstResponder
        switch parts[0] {
        case "run": controller.runCommand(arg)
        case "type": (responder as? NSTextInputClient)?.insertText(arg, replacementRange: NSRange(location: NSNotFound, length: 0))
        case "key": responder?.doCommand(by: Selector(arg))
        case "goto": controller.gotoLine(Int(arg) ?? 1)
        case "press": press(arg)
        case "activate": NSApp.activate(ignoringOtherApps: true)
        case "dump": try? (controller.doc?.buffer.text ?? "").write(toFile: arg, atomically: true, encoding: .utf8)
        case "snap": controller.snapshot(to: arg)
        case "time":
            controller.window.displayIfNeeded()
            FileHandle.standardError.write(Data(String(format: "launch-to-first-frame: %.0f ms\n", Date().timeIntervalSince(launchStart) * 1000).utf8))
        case "winid": FileHandle.standardError.write(Data("winid \(controller.window.windowNumber)\n".utf8))
        case "wait":
            DispatchQueue.main.asyncAfter(deadline: .now() + (Double(arg) ?? 0.5)) { self.runScript(rest) }
            return
        case "quit": NSApp.terminate(nil); return
        case "exit": exit(0)
        default: break
        }
        runScript(rest)
    }

    /// Synthesizes a key press and routes it the way a real one travels:
    /// key bindings, then menu key equivalents, then the first responder.
    private func press(_ spec: String) {
        var parts = spec.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        var key = parts.removeLast()
        if key.isEmpty { key = "+" }
        var flags: NSEvent.ModifierFlags = []
        for p in parts {
            switch p {
            case "cmd": flags.insert(.command)
            case "ctrl": flags.insert(.control)
            case "alt": flags.insert(.option)
            case "shift": flags.insert(.shift)
            default: break
            }
        }
        let codes: [String: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
            "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
            "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, ",": 43, "/": 44, "n": 45,
            "m": 46, ".": 47,
        ]
        let special: [String: (UInt16, Int)] = [
            "up": (126, NSUpArrowFunctionKey), "down": (125, NSDownArrowFunctionKey), "left": (123, NSLeftArrowFunctionKey),
            "right": (124, NSRightArrowFunctionKey), "enter": (36, 13), "tab": (48, 9), "escape": (53, 27), "backspace": (51, 127),
        ]
        var chars = key
        var code = codes[key] ?? 0
        if let (c, u) = special[key] {
            code = c
            chars = String(UnicodeScalar(UInt32(u))!)
            if c >= 123 { flags.insert([.function, .numericPad]) }
        }
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: controller.window.windowNumber, context: nil,
                                       characters: flags.contains(.shift) ? chars.uppercased() : chars,
                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
        if controller.handleKey(e) { return }
        if (flags.contains(.command) || flags.contains(.control)), NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return }
        controller.window.firstResponder?.keyDown(with: e)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if launched { urls.forEach { controller.open($0) } } else { pendingURLs.append(contentsOf: urls) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if launched { controller.appBecameActive() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        controller.prepareToQuit() ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Menus

    @objc private func menuCommand(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        controller.runCommand(id)
    }

    private static func keyEquivalent(_ spec: String) -> (String, NSEvent.ModifierFlags)? {
        guard !spec.contains(" ") else { return nil }
        var parts = spec.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        var key = parts.removeLast()
        if key.isEmpty { key = "+" }
        var mods: NSEvent.ModifierFlags = []
        for p in parts {
            switch p {
            case "cmd": mods.insert(.command)
            case "ctrl": mods.insert(.control)
            case "alt": mods.insert(.option)
            case "shift": mods.insert(.shift)
            default: break
            }
        }
        func fn(_ code: Int) -> String { String(UnicodeScalar(UInt32(code))!) }
        switch key {
        case "enter": return ("\r", mods)
        case "up": return (fn(NSUpArrowFunctionKey), mods)
        case "down": return (fn(NSDownArrowFunctionKey), mods)
        case "left": return (fn(NSLeftArrowFunctionKey), mods)
        case "right": return (fn(NSRightArrowFunctionKey), mods)
        case "f5": return (fn(NSF5FunctionKey), mods)
        default: return key.count == 1 ? (key, mods) : nil
        }
    }

    private func item(_ c: Command) -> NSMenuItem {
        if c.id == "-" { return .separator() }
        var title = c.title
        let item = NSMenuItem(title: title, action: #selector(menuCommand(_:)), keyEquivalent: "")
        if let k = c.keys.first {
            if let (ke, mods) = Self.keyEquivalent(k) {
                item.keyEquivalent = ke
                item.keyEquivalentModifierMask = mods
            } else {
                title += "    " + MainController.pretty(k)
                item.title = title
            }
        }
        item.target = self
        item.representedObject = c.id
        return item
    }

    private func buildMenus() {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            mi.submenu = m
            main.addItem(mi)
            return m
        }
        let cmds = controller.commands

        let app = submenu("Kiln")
        app.addItem(withTitle: "About Kiln", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        cmds.filter { $0.menu == "App" }.forEach { app.addItem(item($0)) }
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Kiln", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Kiln", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        for name in ["File", "Edit", "Selection", "Find", "View", "Goto", "Tools"] {
            let m = submenu(name)
            if name == "Edit" {
                m.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
                let redo = m.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
                redo.keyEquivalentModifierMask = [.command, .shift]
                m.addItem(.separator())
                m.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
                m.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
                m.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
                m.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
                m.addItem(.separator())
            }
            cmds.filter { $0.menu == name }.forEach { m.addItem(item($0)) }
            if name == "View" {
                m.addItem(.separator())
                let fs = m.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
                fs.keyEquivalentModifierMask = [.command, .control]
            }
        }
        let win = submenu("Window")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }
}
