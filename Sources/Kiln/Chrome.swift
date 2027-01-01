import AppKit
import KilnCore

extension NSColor {
    convenience init(rgba: UInt32) {
        self.init(srgbRed: CGFloat((rgba >> 24) & 0xFF) / 255, green: CGFloat((rgba >> 16) & 0xFF) / 255,
                  blue: CGFloat((rgba >> 8) & 0xFF) / 255, alpha: CGFloat(rgba & 0xFF) / 255)
    }
    convenience init(hex: UInt32) { self.init(rgba: (hex << 8) | 0xFF) }
}

/// Colors for everything around the text area (side bar, tabs, status bar, panels).
struct Chrome {
    var dark: Bool
    var sidebarBg, sidebarText, sidebarSel, sidebarHeader: NSColor
    var tabBarBg, tabText, tabActiveText, tabHover: NSColor
    var statusBg, statusText: NSColor
    var border: NSColor
    var panelBg, panelText, panelDim, panelSel, panelMatch: NSColor

    static func make(dark: Bool) -> Chrome {
        if dark {
            return Chrome(dark: true,
                sidebarBg: NSColor(hex: 0x21221D), sidebarText: NSColor(hex: 0xB8B8B0), sidebarSel: NSColor(hex: 0x3A3B35), sidebarHeader: NSColor(hex: 0x7C7D75),
                tabBarBg: NSColor(hex: 0x1A1B17), tabText: NSColor(hex: 0x8F908A), tabActiveText: NSColor(hex: 0xF0F0EA), tabHover: NSColor(hex: 0x24251F),
                statusBg: NSColor(hex: 0x1A1B17), statusText: NSColor(hex: 0xA0A19A),
                border: NSColor(hex: 0x101010),
                panelBg: NSColor(hex: 0x2C2D28), panelText: NSColor(hex: 0xE4E4DE), panelDim: NSColor(hex: 0x86877F), panelSel: NSColor(hex: 0x45463F), panelMatch: NSColor(hex: 0xFFFFFF))
        }
        return Chrome(dark: false,
            sidebarBg: NSColor(hex: 0xE8E8E8), sidebarText: NSColor(hex: 0x3A3A3A), sidebarSel: NSColor(hex: 0xCFCFCF), sidebarHeader: NSColor(hex: 0x8A8A8A),
            tabBarBg: NSColor(hex: 0xD2D2D2), tabText: NSColor(hex: 0x5A5A5A), tabActiveText: NSColor(hex: 0x1A1A1A), tabHover: NSColor(hex: 0xDCDCDC),
            statusBg: NSColor(hex: 0xDADADA), statusText: NSColor(hex: 0x4A4A4A),
            border: NSColor(hex: 0xB4B4B4),
            panelBg: NSColor(hex: 0xF2F2F2), panelText: NSColor(hex: 0x222222), panelDim: NSColor(hex: 0x808080), panelSel: NSColor(hex: 0xD4D4D4), panelMatch: NSColor(hex: 0x000000))
    }
}

/// A plain container whose subviews are positioned by a closure.
final class LayoutView: NSView {
    var onLayout: ((NSRect) -> Void)?
    var background: NSColor? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); onLayout?(bounds) }
    override func draw(_ dirtyRect: NSRect) {
        if let b = background { b.setFill(); dirtyRect.fill() }
    }
}
