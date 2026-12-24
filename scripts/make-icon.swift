// Draws Vertical Dock's app icon: the brand mark (Sources/DockCore/BrandMark.swift)
// on an indigo tile. Writes Resources/AppIcon.icns. Run with scripts/make-icon.sh.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1]) // an .iconset folder
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

func draw(size s: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s), pixelsHigh: Int(s),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let u = s / 1024 // design units: a 1024-point canvas

    // Tile: macOS icon grid, 824 points with rounded corners, centered.
    let tile = NSRect(x: 100 * u, y: 100 * u, width: 824 * u, height: 824 * u)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185 * u, yRadius: 185 * u)
    NSGradient(starting: rgb(88, 86, 214), ending: rgb(43, 37, 112))!.draw(in: tilePath, angle: -90)
    rgb(255, 255, 255, 0.12).setStroke()
    tilePath.lineWidth = 4 * u
    tilePath.stroke()

    // The mark, larger where there are few pixels to read it with.
    let side: CGFloat = (s <= 32 ? 640 : 540) * u
    let square = CGRect(x: (s - side) / 2, y: (s - side) / 2, width: side, height: side)
    func capsule(_ part: CGRect, _ color: NSColor) {
        let r = BrandMark.place(part, in: square)
        let radius = min(r.width, r.height) / 2
        color.setFill()
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
    }
    for (i, row) in BrandMark.rows.enumerated() {
        capsule(row, rgb(255, 255, 255, i == BrandMark.front ? 1 : 0.45))
    }
    capsule(BrandMark.bar, rgb(255, 184, 76))

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let png = draw(size: px).representation(using: .png, properties: [:])!
        try! png.write(to: out.appendingPathComponent(name))
    }
}
print("Drew \(out.path)")
