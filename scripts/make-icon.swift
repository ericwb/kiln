// Renders the app icon to a 1024px PNG. Usage: swift scripts/make-icon.swift out.png
import AppKit

let size = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func color(_ hex: UInt32, _ a: Double = 1) -> NSColor {
    NSColor(srgbRed: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: a)
}
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
NSGradient(starting: color(0x34352E), ending: color(0x1C1D18))!.draw(in: shape, angle: -90)
shape.addClip()

// Code lines, drawn as syntax-colored bars (y measured from the top of the body).
let rows: [[(UInt32, Double)]] = [
    [(0xF92672, 3), (0xA6E22E, 5)],
    [(0, 1), (0x66D9EF, 2), (0xF8F8F2, 4), (0xF92672, 1), (0xAE81FF, 2)],
    [(0, 1), (0xF92672, 2), (0xF8F8F2, 3), (0xE6DB74, 5)],
    [(0, 2), (0xF8F8F2, 4), (0xF92672, 1), (0xE6DB74, 3)],
    [(0, 2), (0x75715E, 7)],
    [(0, 1), (0xF92672, 3), (0xF8F8F2, 2)],
    [(0xA6E22E, 4), (0xF8F8F2, 1), (0xAE81FF, 2)],
]
let unit = 52.0, barH = 44.0, pitch = 86.0
var y = body.maxY - 150
for row in rows {
    var x = body.minX + 110
    for (hex, n) in row {
        let w = n * unit
        if hex != 0 {
            color(hex).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: y - barH, width: w - 16, height: barH), xRadius: 14, yRadius: 14).fill()
        }
        x += w
    }
    y -= pitch
}
// Minimap strip with its viewport box.
color(0xF8F8F2, 0.07).setFill()
NSRect(x: body.maxX - 150, y: body.minY, width: 150, height: body.height).fill()
color(0xF8F8F2, 0.16).setFill()
NSRect(x: body.maxX - 150, y: body.maxY - 330, width: 150, height: 210).fill()
// Caret
color(0xFD971F).setFill()
NSBezierPath(roundedRect: NSRect(x: body.minX + 110 + 5 * unit + 6, y: body.maxY - 150 - 5 * pitch - barH - 10, width: 14, height: barH + 20), xRadius: 7, yRadius: 7).fill()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
