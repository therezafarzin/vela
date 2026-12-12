// Usage: swift scripts/GenerateIcon.swift <output.iconset-dir>
// Draws an original icon (rounded square, chip + thermometer glyph) at all required sizes.
import AppKit
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px), r = NSRect(x: s * 0.06, y: s * 0.06, width: s * 0.88, height: s * 0.88)
    let bg = NSBezierPath(roundedRect: r, xRadius: s * 0.2, yRadius: s * 0.2)
    NSGradient(colors: [NSColor(calibratedRed: 0.10, green: 0.14, blue: 0.20, alpha: 1), NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.10, alpha: 1)])!.draw(in: bg, angle: -90)
    let chip = NSBezierPath(roundedRect: NSRect(x: s * 0.30, y: s * 0.30, width: s * 0.40, height: s * 0.40), xRadius: s * 0.06, yRadius: s * 0.06)
    NSColor(calibratedRed: 0.30, green: 0.85, blue: 0.45, alpha: 1).setStroke(); chip.lineWidth = s * 0.03; chip.stroke()
    for i in 0..<4 { let o = s * (0.36 + 0.09 * CGFloat(i))
        for (a, b) in [(o, s * 0.24), (o, s * 0.70), (s * 0.24, o), (s * 0.70, o)] { let p = NSBezierPath(); p.move(to: NSPoint(x: a, y: b)); p.line(to: NSPoint(x: a == o ? a : (a < s / 2 ? a + s * 0.06 : a + s * 0.06 - 0.0), y: b == o ? b : (b < s / 2 ? b + s * 0.06 : b + s * 0.06))); p.lineWidth = s * 0.02; p.stroke() } }
    NSColor(calibratedRed: 1, green: 0.55, blue: 0.2, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: s * 0.42, y: s * 0.42, width: s * 0.16, height: s * 0.16)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
