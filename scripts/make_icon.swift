import AppKit

// Renders the app icon (a small treemap on a rounded tile) into an .iconset folder.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(starting: NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.18, alpha: 1),
               ending: NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.09, alpha: 1))!.draw(in: tilePath, angle: -90)
    tilePath.addClip()
    let inner = tile.insetBy(dx: 70 * s, dy: 70 * s)
    let blocks: [(CGFloat, CGFloat, CGFloat, CGFloat, NSColor)] = [
        (0, 0, 0.58, 1, NSColor(calibratedRed: 0.18, green: 0.47, blue: 0.98, alpha: 1)),
        (0.58, 0.45, 0.42, 0.55, NSColor(calibratedRed: 1.0, green: 0.6, blue: 0.0, alpha: 1)),
        (0.58, 0.0, 0.24, 0.45, NSColor(calibratedRed: 0.16, green: 0.78, blue: 0.31, alpha: 1)),
        (0.82, 0.2, 0.18, 0.25, NSColor(calibratedRed: 0.94, green: 0.24, blue: 0.24, alpha: 1)),
        (0.82, 0.0, 0.18, 0.2, NSColor(calibratedRed: 0.7, green: 0.31, blue: 0.94, alpha: 1)),
    ]
    for (x, y, w, h, color) in blocks {
        let rect = NSRect(x: inner.minX + x * inner.width, y: inner.minY + y * inner.height,
                          width: w * inner.width, height: h * inner.height).insetBy(dx: 7 * s, dy: 7 * s)
        let path = NSBezierPath(roundedRect: rect, xRadius: 26 * s, yRadius: 26 * s)
        NSGradient(starting: color.highlight(withLevel: 0.35)!, ending: color.shadow(withLevel: 0.25)!)!.draw(in: path, relativeCenterPosition: NSPoint(x: -0.4, y: 0.4))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let rep = drawIcon(size: CGFloat(base * scale))
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
