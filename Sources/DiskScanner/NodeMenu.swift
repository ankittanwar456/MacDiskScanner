import AppKit
import UniformTypeIdentifiers

final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = enabled
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}

@MainActor
enum NodeMenu {
    static func build(for nodes: [FileNode], model: ScanModel, includeAncestors: Bool = false) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let real = nodes.filter { !$0.isSynthetic }
        guard let first = nodes.first else { return menu }

        if first.isSynthetic {
            let info = NSMenuItem(title: "Space macOS reports as used but that couldn't be scanned", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            if !model.hasFullDiskAccess {
                menu.addItem(ActionMenuItem("Grant Full Disk Access…", symbol: "lock.open") { Permissions.openFullDiskAccessSettings() })
            }
            return menu
        }

        menu.addItem(ActionMenuItem("Open", symbol: "arrow.up.forward.app", enabled: real.count == 1) { model.open(first) })
        menu.addItem(ActionMenuItem("Reveal in Finder", symbol: "folder", enabled: !real.isEmpty) { model.reveal(real) })
        menu.addItem(ActionMenuItem(real.count > 1 ? "Copy Paths" : "Copy Path", symbol: "doc.on.doc", enabled: !real.isEmpty) {
            model.copyPaths(real)
        })
        menu.addItem(.separator())

        let zoomTarget = first.isDirectory ? first : first.parent
        menu.addItem(ActionMenuItem("Zoom Treemap Here", symbol: "plus.magnifyingglass", enabled: zoomTarget != nil && nodes.count == 1) {
            if let zoomTarget { model.zoom(into: zoomTarget) }
        })
        if !first.isDirectory {
            let ext = first.fileExtension
            let label = ext.isEmpty ? "files without an extension" : ".\(ext) files"
            menu.addItem(ActionMenuItem("Highlight \(label)", symbol: "paintbrush") { model.highlightedExtension = ext })
        }

        if includeAncestors, nodes.count == 1 {
            let parents = NSMenuItem(title: "Select Enclosing Folder", action: nil, keyEquivalent: "")
            parents.image = NSImage(systemSymbolName: "arrow.up.to.line", accessibilityDescription: nil)
            let submenu = NSMenu()
            for ancestor in first.ancestors {
                let item = ActionMenuItem("\(ancestor.name)  —  \(Format.bytes(ancestor.allocatedSize))") {
                    model.select([ancestor], from: .other)
                }
                item.image = IconCache.icon(for: ancestor)
                submenu.addItem(item)
            }
            parents.submenu = submenu
            menu.addItem(parents)
        }

        menu.addItem(.separator())
        let removable = model.canRemove(nodes)
        menu.addItem(ActionMenuItem("Move to Trash", symbol: "trash", enabled: removable) { model.remove(nodes, mode: .trash) })
        menu.addItem(ActionMenuItem("Delete Immediately…", symbol: "xmark.bin", enabled: removable) { model.remove(nodes, mode: .permanent) })
        if nodes.contains(where: \.isDirectory) {
            let emptiable = model.canRemoveContents(of: nodes)
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem("Move Folder Contents to Trash", symbol: "trash.slash", enabled: emptiable) {
                model.removeContents(of: nodes, mode: .trash)
            })
            menu.addItem(ActionMenuItem("Delete Folder Contents Immediately…", symbol: "xmark.bin", enabled: emptiable) {
                model.removeContents(of: nodes, mode: .permanent)
            })
        }
        return menu
    }
}

@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for node: FileNode) -> NSImage {
        if node.isSynthetic { return symbol("externaldrive.badge.questionmark") }
        if node.flags.contains(.mountPoint) { return symbol("externaldrive") }
        let ext: String = {
            guard let dot = node.name.lastIndex(of: "."), dot != node.name.startIndex else { return "" }
            return node.name[node.name.index(after: dot)...].lowercased()
        }()
        let key = node.isDirectory ? "dir:" + ext : ext
        if let cached = cache[key] { return cached }
        let type: UTType
        if node.isDirectory {
            if let packageType = UTType(filenameExtension: ext), packageType.conforms(to: .package) {
                type = packageType
            } else {
                type = .folder
            }
        } else {
            type = UTType(filenameExtension: ext) ?? .data
        }
        let image = NSWorkspace.shared.icon(for: type)
        image.size = NSSize(width: 16, height: 16)
        cache[key] = image
        return image
    }

    private static func symbol(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSWorkspace.shared.icon(for: .folder)
    }
}
