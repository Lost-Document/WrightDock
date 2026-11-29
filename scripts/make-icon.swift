// Draws Vertical Dock's app icon: a short left-aligned list of text lines,
// one highlighted with the thin running bar beside it, like a row in the dock.
// Writes Resources/AppIcon.icns. Run with scripts/make-icon.sh.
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
    NSGradient(starting: rgb(46, 52, 66), ending: rgb(24, 27, 36))!.draw(in: tilePath, angle: -90)
    rgb(255, 255, 255, 0.08).setStroke()
    tilePath.lineWidth = 4 * u
    tilePath.stroke()

    // Four "names", left-aligned, different lengths. Top to bottom.
    let left: CGFloat = 248 * u
    let lineHeight: CGFloat = 54 * u
    let rows: [(width: CGFloat, y: CGFloat)] = [(430, 652), (520, 532), (360, 412), (470, 292)]
    let selected = 1

    for (i, row) in rows.enumerated() {
        let y = row.y * u
        if i == selected {
            // Soft highlight behind the row, as for the app in front.
            let pill = NSRect(x: left - 64 * u, y: y - 34 * u, width: row.width * u + 128 * u, height: lineHeight + 68 * u)
            rgb(255, 255, 255, 0.10).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 40 * u, yRadius: 40 * u).fill()
            // The running bar at the row's left edge.
            let bar = NSRect(x: left - 44 * u, y: y - 6 * u, width: 18 * u, height: lineHeight + 12 * u)
            rgb(255, 255, 255, 0.95).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 9 * u, yRadius: 9 * u).fill()
        }
        let line = NSRect(x: left, y: y, width: row.width * u, height: lineHeight)
        (i == selected ? rgb(255, 255, 255, 0.96) : rgb(255, 255, 255, 0.42)).setFill()
        NSBezierPath(roundedRect: line, xRadius: lineHeight / 2, yRadius: lineHeight / 2).fill()
    }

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
