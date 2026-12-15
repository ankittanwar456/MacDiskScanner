import AppKit
import SwiftUI

final class TreemapNSView: NSView {
    weak var model: ScanModel?
    private var root: FileNode?
    private var revision = -1
    private var highlight: String?
    private var selection: [FileNode] = []
    private var hovered: (node: FileNode, rect: TRect)?
    private var image: CGImage?
    private var imageScale: CGFloat = 1
    private var needsRender = true
    private var trackingArea: NSTrackingArea?
    private let renderer = TreemapRenderer()

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(root: FileNode?, revision: Int, highlight: String?, selection: [FileNode]) {
        if root !== self.root || revision != self.revision || highlight != self.highlight {
            self.root = root
            self.revision = revision
            self.highlight = highlight
            hovered = nil
            needsRender = true
            needsDisplay = true
        }
        if selection != self.selection {
            self.selection = selection
            needsDisplay = true
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsRender = true
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        needsRender = true
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsRender = true
        needsDisplay = true
    }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? 2 }
    private var pixelBounds: TRect { TRect(x: 0, y: 0, w: Double(bounds.width * imageScale), h: Double(bounds.height * imageScale)) }

    private func renderIfNeeded() {
        guard needsRender, !inLiveResize else { return }
        needsRender = false
        guard let root, let model, bounds.width > 1, bounds.height > 1 else { image = nil; return }
        imageScale = backingScale
        image = renderer.render(root: root, width: Int(bounds.width * imageScale), height: Int(bounds.height * imageScale)) { node in
            MainActor.assumeIsolated { model.color(for: node) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        renderIfNeeded()
        NSColor(calibratedWhite: 0.12, alpha: 1).setFill()
        bounds.fill()
        guard let image, let root, let context = NSGraphicsContext.current?.cgContext else {
            drawPlaceholder()
            return
        }
        context.saveGState()
        context.interpolationQuality = inLiveResize ? .low : .none
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: bounds)
        context.restoreGState()
        if inLiveResize { return }

        for node in selection.prefix(200) where node.isDescendant(of: root) {
            guard let rect = TreemapLayout.rect(of: node, root: root, bounds: pixelBounds) else { continue }
            let frame = rect.scaled(1 / Double(imageScale)).cgRect.insetBy(dx: 1, dy: 1)
            NSColor.black.withAlphaComponent(0.8).setStroke()
            strokeRect(frame, width: 3)
            NSColor.systemYellow.setStroke()
            strokeRect(frame, width: 1.5)
        }
        if let hovered {
            let frame = hovered.rect.scaled(1 / Double(imageScale)).cgRect.insetBy(dx: 0.5, dy: 0.5)
            NSColor.white.withAlphaComponent(0.9).setStroke()
            strokeRect(frame, width: 1)
        }
    }

    private func strokeRect(_ rect: CGRect, width: CGFloat) {
        let path = NSBezierPath(rect: rect)
        path.lineWidth = width
        path.stroke()
    }

    private func drawPlaceholder() {
        let text = "No data" as NSString
        let attributes: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 13)]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    private func hit(_ event: NSEvent) -> (node: FileNode, rect: TRect)? {
        guard let root, image != nil, !needsRender else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let scale = Double(imageScale)
        guard let (node, rect) = TreemapLayout.hitTest(root: root, bounds: pixelBounds, x: Double(point.x) * scale, y: Double(point.y) * scale) else {
            return nil
        }
        return (node, rect)
    }

    override func mouseMoved(with event: NSEvent) {
        let result = hit(event)
        if result?.node !== hovered?.node {
            hovered = result
            needsDisplay = true
            model?.hover.node = result?.node
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        needsDisplay = true
        model?.hover.node = nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let model, let (node, _) = hit(event) else { return }
        if event.clickCount == 2 {
            model.zoom(into: node.isDirectory ? node : (node.parent ?? node))
        } else if event.modifierFlags.contains(.command), !node.isSynthetic {
            var nodes = model.selection
            if let index = nodes.firstIndex(of: node) { nodes.remove(at: index) } else { nodes.append(node) }
            model.select(nodes, from: .treemap)
        } else {
            model.select([node], from: .treemap)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model, let (node, _) = hit(event) else { return nil }
        if !model.selection.contains(node) { model.select([node], from: .treemap) }
        return NodeMenu.build(for: model.selection, model: model, includeAncestors: true)
    }

    override func keyDown(with event: NSEvent) {
        guard let model else { return super.keyDown(with: event) }
        if event.keyCode == 51 && event.modifierFlags.contains(.command) {
            model.remove(model.selection, mode: event.modifierFlags.contains(.option) ? .permanent : .trash)
        } else if event.keyCode == 126 && event.modifierFlags.contains(.command) {
            model.zoomOut()
        } else {
            super.keyDown(with: event)
        }
    }
}

struct TreemapView: NSViewRepresentable {
    @ObservedObject var model: ScanModel

    func makeNSView(context: Context) -> TreemapNSView {
        let view = TreemapNSView()
        view.model = model
        return view
    }

    func updateNSView(_ view: TreemapNSView, context: Context) {
        view.update(root: model.treemapRoot, revision: model.revision, highlight: model.highlightedExtension, selection: model.selection)
    }
}
