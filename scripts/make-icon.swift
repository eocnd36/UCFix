// App icon: teal→blue gradient squircle with two screens and a ⇄ arrow (1024 canvas, 824 rounded rect grid).
// swift scripts/make-icon.swift Resources/AppIcon.iconset
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px) / 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let rect = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    NSGradient(colors: [NSColor(red: 0.16, green: 0.62, blue: 0.78, alpha: 1), NSColor(red: 0.10, green: 0.25, blue: 0.62, alpha: 1)])!
        .draw(in: NSBezierPath(roundedRect: rect, xRadius: 185 * s, yRadius: 185 * s), angle: -90)
    NSColor.white.withAlphaComponent(0.92).setStroke()
    for x in [200.0, 540.0] {
        let screen = NSBezierPath(roundedRect: NSRect(x: x * s, y: 430 * s, width: 284 * s, height: 200 * s), xRadius: 22 * s, yRadius: 22 * s)
        screen.lineWidth = 26 * s
        screen.stroke()
        let stand = NSBezierPath(); stand.move(to: NSPoint(x: (x + 102) * s, y: 380 * s)); stand.line(to: NSPoint(x: (x + 182) * s, y: 380 * s))
        stand.lineWidth = 26 * s; stand.lineCapStyle = .round; stand.stroke()
    }
    let cfg = NSImage.SymbolConfiguration(pointSize: 210 * s, weight: .bold)
    if let arrow = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let tinted = NSImage(size: arrow.size, flipped: false) { r in
            arrow.draw(in: r); NSColor.white.set(); r.fill(using: .sourceAtop); return true
        }
        tinted.draw(in: NSRect(x: 512 * s - arrow.size.width / 2, y: 230 * s - arrow.size.height / 2, width: arrow.size.width, height: arrow.size.height))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
