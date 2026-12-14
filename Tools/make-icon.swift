// Draws the app icon (an isometric printed cube on a build plate) into an .iconset.
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: s / 1024, y: s / 1024)

    // Squircle background
    let bg = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(srgbRed: 0.17, green: 0.19, blue: 0.23, alpha: 1),
               ending: NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1))!.draw(in: bg, angle: -90)

    // Plate grid
    NSColor(white: 1, alpha: 0.10).setStroke()
    let c = NSPoint(x: 512, y: 380)
    func iso(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> NSPoint {
        NSPoint(x: c.x + (x - y) * 0.866, y: c.y + (x + y) * 0.5 + z)
    }
    for i in stride(from: -300, through: 300, by: 60) {
        let a = NSBezierPath(); a.move(to: iso(CGFloat(i), -300, 0)); a.line(to: iso(CGFloat(i), 300, 0)); a.lineWidth = 3; a.stroke()
        let b = NSBezierPath(); b.move(to: iso(-300, CGFloat(i), 0)); b.line(to: iso(300, CGFloat(i), 0)); b.lineWidth = 3; b.stroke()
    }

    // Cube
    let h: CGFloat = 170, z: CGFloat = 300
    func face(_ pts: [NSPoint], _ color: NSColor) {
        let p = NSBezierPath(); p.move(to: pts[0]); pts.dropFirst().forEach { p.line(to: $0) }; p.close()
        color.setFill(); p.fill()
    }
    let orange = NSColor(srgbRed: 0.96, green: 0.58, blue: 0.20, alpha: 1)
    face([iso(-h, -h, z), iso(h, -h, z), iso(h, h, z), iso(-h, h, z)], orange.highlight(withLevel: 0.25)!)          // top
    face([iso(-h, -h, 0), iso(h, -h, 0), iso(h, -h, z), iso(-h, -h, z)], orange)                                    // right
    face([iso(-h, -h, 0), iso(-h, h, 0), iso(-h, h, z), iso(-h, -h, z)], orange.shadow(withLevel: 0.28)!)           // left
    // Layer lines
    NSColor(white: 0, alpha: 0.10).setStroke()
    for k in stride(from: 24, to: Int(z), by: 24) {
        let l = NSBezierPath(); l.lineWidth = 3
        l.move(to: iso(-h, h, CGFloat(k))); l.line(to: iso(-h, -h, CGFloat(k))); l.line(to: iso(h, -h, CGFloat(k))); l.stroke()
    }
    // "3MF" label
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 120, weight: .heavy),
                                                .foregroundColor: NSColor(white: 1, alpha: 0.92)]
    let str = NSAttributedString(string: "3MF", attributes: attrs)
    let sz = str.size()
    str.draw(at: NSPoint(x: 512 - sz.width / 2, y: 150))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
