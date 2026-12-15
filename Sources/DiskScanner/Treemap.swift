import CoreGraphics
import Foundation

struct TRect {
    var x: Double, y: Double, w: Double, h: Double

    func contains(_ px: Double, _ py: Double) -> Bool { px >= x && px < x + w && py >= y && py < y + h }
    var cgRect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
    func scaled(_ s: Double) -> TRect { TRect(x: x * s, y: y * s, w: w * s, h: h * s) }
}

struct RGB {
    var r: Double, g: Double, b: Double
    static let gray = RGB(r: 150, g: 150, b: 150)
    static let dimmed = RGB(r: 58, g: 58, b: 62)
    static let unscanned = RGB(r: 92, g: 92, b: 98)
}

/// Squarified treemap layout (Bruls, Huijsen, van Wijk). Expects children sorted by size, largest first.
enum TreemapLayout {
    /// A folder whose rectangle is this small is drawn as a single block instead of being subdivided.
    static func drawsAsBlock(_ node: FileNode, _ rect: TRect) -> Bool {
        !node.isDirectory || node.children.isEmpty || node.allocatedSize <= 0 || rect.w < 3 || rect.h < 3
    }

    /// Calls `visit` for each child with its rectangle; return false from `visit` to stop early.
    static func layout(_ node: FileNode, in rect: TRect, _ visit: (FileNode, TRect) -> Bool) {
        let items = node.children
        var remaining = Double(node.allocatedSize)
        guard remaining > 0 else { return }
        var x = rect.x, y = rect.y, w = rect.w, h = rect.h
        var i = 0
        let n = items.count

        while i < n, w > 0, h > 0, remaining > 0 {
            let first = Double(items[i].allocatedSize)
            if first <= 0 { break }
            let scale = (w * h) / remaining
            let side = min(w, h)
            let maxArea = first * scale
            var rowArea = maxArea
            var worst = aspect(rowArea, maxArea, maxArea, side)
            var j = i + 1
            while j < n {
                let area = Double(items[j].allocatedSize) * scale
                if area <= 0 { break }
                let candidate = aspect(rowArea + area, maxArea, area, side)
                if candidate > worst { break }
                rowArea += area
                worst = candidate
                j += 1
            }

            let isLastRow = j >= n || items[j].allocatedSize <= 0
            if w >= h {
                let stripWidth = isLastRow ? w : rowArea / h
                var cy = y
                for k in i..<j {
                    let itemHeight = k == j - 1 ? (y + h - cy) : Double(items[k].allocatedSize) * scale / stripWidth
                    if !visit(items[k], TRect(x: x, y: cy, w: stripWidth, h: itemHeight)) { return }
                    cy += itemHeight
                }
                x += stripWidth
                w -= stripWidth
            } else {
                let stripHeight = isLastRow ? h : rowArea / w
                var cx = x
                for k in i..<j {
                    let itemWidth = k == j - 1 ? (x + w - cx) : Double(items[k].allocatedSize) * scale / stripHeight
                    if !visit(items[k], TRect(x: cx, y: y, w: itemWidth, h: stripHeight)) { return }
                    cx += itemWidth
                }
                y += stripHeight
                h -= stripHeight
            }
            remaining -= rowArea / scale
            i = j
        }
    }

    private static func aspect(_ rowArea: Double, _ maxArea: Double, _ minArea: Double, _ side: Double) -> Double {
        let side2 = side * side
        let row2 = rowArea * rowArea
        return max(side2 * maxArea / row2, row2 / (side2 * minArea))
    }

    static func hitTest(root: FileNode, bounds: TRect, x: Double, y: Double) -> (FileNode, TRect)? {
        guard bounds.contains(x, y) else { return nil }
        var node = root
        var rect = bounds
        while !drawsAsBlock(node, rect) {
            var found: (FileNode, TRect)?
            layout(node, in: rect) { child, childRect in
                if childRect.contains(x, y) { found = (child, childRect); return false }
                return true
            }
            guard let found else { break }
            (node, rect) = found
        }
        return (node, rect)
    }

    /// Rectangle of `target` inside the treemap of `root`, or nil if it isn't visible there.
    static func rect(of target: FileNode, root: FileNode, bounds: TRect) -> TRect? {
        var chain: [FileNode] = [target]
        var cursor = target
        while cursor !== root {
            guard let parent = cursor.parent else { return nil }
            chain.append(parent)
            cursor = parent
        }
        chain.reverse()
        var rect = bounds
        for index in 1..<max(chain.count, 1) {
            let parent = chain[index - 1]
            if drawsAsBlock(parent, rect) { return rect }
            var found: TRect?
            layout(parent, in: rect) { child, childRect in
                if child === chain[index] { found = childRect; return false }
                return true
            }
            guard let found else { return nil }
            rect = found
        }
        return rect
    }
}

/// Cushion treemap renderer (van Wijk & van de Wetering), the shaded look of WinDirStat/WizTree.
struct TreemapRenderer {
    var ambientLight = 0.15
    var cushionHeight = 0.38
    var scaleFactor = 0.91
    var brightness = 1.18
    private let light: (x: Double, y: Double, z: Double) = {
        let (x, y, z) = (-1.0, -1.0, 10.0)
        let length = (x * x + y * y + z * z).squareRoot()
        return (x / length, y / length, z / length)
    }()

    private typealias Surface = (Double, Double, Double, Double)

    func render(root: FileNode, width: Int, height: Int, color: (FileNode) -> RGB) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt32](repeating: 0xFF20_2024, count: width * height)
        pixels.withUnsafeMutableBufferPointer { buffer in
            var canvas = Canvas(pixels: buffer.baseAddress!, width: width, height: height)
            draw(root, TRect(x: 0, y: 0, w: Double(width), h: Double(height)), (0, 0, 0, 0), cushionHeight, &canvas, color)
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private struct Canvas {
        let pixels: UnsafeMutablePointer<UInt32>
        let width: Int
        let height: Int
    }

    private func draw(_ node: FileNode, _ rect: TRect, _ parentSurface: Surface, _ h: Double,
                      _ canvas: inout Canvas, _ color: (FileNode) -> RGB) {
        var surface = parentSurface
        addRidge(rect, &surface, h)
        if TreemapLayout.drawsAsBlock(node, rect) {
            let leaf = node.isDirectory ? node.dominantLeaf : node
            shade(rect, surface, color(leaf), &canvas)
            return
        }
        let childHeight = h * scaleFactor
        TreemapLayout.layout(node, in: rect) { child, childRect in
            draw(child, childRect, surface, childHeight, &canvas, color)
            return true
        }
    }

    private func addRidge(_ rect: TRect, _ s: inout Surface, _ h: Double) {
        guard rect.w > 0, rect.h > 0 else { return }
        let h4 = 4 * h
        let wf = h4 / rect.w
        s.2 += wf * (2 * rect.x + rect.w)
        s.0 -= wf
        let hf = h4 / rect.h
        s.3 += hf * (2 * rect.y + rect.h)
        s.1 -= hf
    }

    private func shade(_ rect: TRect, _ s: Surface, _ rgb: RGB, _ canvas: inout Canvas) {
        let x0 = max(0, Int(rect.x.rounded())), x1 = min(canvas.width, Int((rect.x + rect.w).rounded()))
        let y0 = max(0, Int(rect.y.rounded())), y1 = min(canvas.height, Int((rect.y + rect.h).rounded()))
        guard x1 > x0, y1 > y0 else { return }
        let diffuse = 1 - ambientLight
        let r = rgb.r * brightness, g = rgb.g * brightness, b = rgb.b * brightness
        for py in y0..<y1 {
            let ny = -(2 * s.1 * (Double(py) + 0.5) + s.3)
            let row = canvas.pixels + py * canvas.width
            for px in x0..<x1 {
                let nx = -(2 * s.0 * (Double(px) + 0.5) + s.2)
                var cosa = (nx * light.x + ny * light.y + light.z) / (nx * nx + ny * ny + 1).squareRoot()
                if cosa > 1 { cosa = 1 }
                let intensity = max(0, diffuse * cosa) + ambientLight
                let red = UInt32(min(255, r * intensity))
                let green = UInt32(min(255, g * intensity))
                let blue = UInt32(min(255, b * intensity))
                row[px] = 0xFF00_0000 | (red << 16) | (green << 8) | blue
            }
        }
    }
}

enum ExtensionPalette {
    private static let vivid: [RGB] = [
        RGB(r: 46, g: 120, b: 250), RGB(r: 255, g: 152, b: 0), RGB(r: 40, g: 200, b: 80),
        RGB(r: 240, g: 60, b: 60), RGB(r: 180, g: 80, b: 240), RGB(r: 0, g: 200, b: 220),
        RGB(r: 250, g: 210, b: 0), RGB(r: 255, g: 70, b: 150), RGB(r: 150, g: 110, b: 70),
        RGB(r: 100, g: 100, b: 255), RGB(r: 120, g: 220, b: 180), RGB(r: 255, g: 120, b: 80),
        RGB(r: 160, g: 210, b: 40), RGB(r: 230, g: 130, b: 220), RGB(r: 70, g: 160, b: 180),
        RGB(r: 210, g: 170, b: 90),
    ]
    private static let muted: [RGB] = [
        RGB(r: 120, g: 140, b: 170), RGB(r: 170, g: 140, b: 120), RGB(r: 130, g: 160, b: 130),
        RGB(r: 160, g: 130, b: 160), RGB(r: 150, g: 150, b: 110), RGB(r: 110, g: 155, b: 155),
    ]

    static func assign(_ extensions: [ExtensionStat]) -> [String: RGB] {
        var map: [String: RGB] = [:]
        var paletteIndex = 0
        for stat in extensions {
            if stat.ext.isEmpty {
                map[""] = RGB.gray
            } else if paletteIndex < vivid.count {
                map[stat.ext] = vivid[paletteIndex]
                paletteIndex += 1
            } else {
                var hasher = Hasher()
                hasher.combine(stat.ext)
                map[stat.ext] = muted[Int(hasher.finalize().magnitude % UInt(muted.count))]
            }
        }
        return map
    }
}
