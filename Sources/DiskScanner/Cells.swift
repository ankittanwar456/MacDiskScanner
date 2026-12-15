import AppKit

/// Column definitions shared by the tree and file tables.
enum Column: String {
    case name, percent, size, logical, files, folders, modified, folder, kind

    var title: String {
        switch self {
        case .name: "Name"
        case .percent: "% of Parent"
        case .size: "Size"
        case .logical: "Logical Size"
        case .files: "Files"
        case .folders: "Folders"
        case .modified: "Modified"
        case .folder: "Folder"
        case .kind: "Type"
        }
    }

    var width: CGFloat {
        switch self {
        case .name: 320
        case .percent: 130
        case .size, .logical: 90
        case .files, .folders: 80
        case .modified: 140
        case .folder: 380
        case .kind: 70
        }
    }

    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

    func makeTableColumn(defaultAscending: Bool) -> NSTableColumn {
        let column = NSTableColumn(identifier: identifier)
        column.title = title
        column.width = width
        column.minWidth = 40
        column.sortDescriptorPrototype = NSSortDescriptor(key: rawValue, ascending: defaultAscending)
        if self != .name && self != .folder && self != .kind {
            column.headerCell.alignment = .right
        }
        return column
    }

    static func compare(_ a: FileNode, _ b: FileNode, by column: Column, ascending: Bool) -> Bool {
        let ordered: Bool
        switch column {
        case .name, .kind, .folder:
            let lhs = column == .kind ? a.fileExtension : a.name
            let rhs = column == .kind ? b.fileExtension : b.name
            let result = lhs.localizedStandardCompare(rhs)
            if result == .orderedSame { return false }
            ordered = result == .orderedAscending
        case .percent, .size:
            if a.allocatedSize == b.allocatedSize { return false }
            ordered = a.allocatedSize < b.allocatedSize
        case .logical:
            if a.logicalSize == b.logicalSize { return false }
            ordered = a.logicalSize < b.logicalSize
        case .files:
            if a.fileCount == b.fileCount { return false }
            ordered = a.fileCount < b.fileCount
        case .folders:
            if a.folderCount == b.folderCount { return false }
            ordered = a.folderCount < b.folderCount
        case .modified:
            if a.modified == b.modified { return false }
            ordered = a.modified < b.modified
        }
        return ascending ? ordered : !ordered
    }
}

final class NameCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("NameCell")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyDown
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        addSubview(icon)
        addSubview(label)
        imageView = icon
        textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @MainActor
    func configure(_ node: FileNode, showsPath: Bool = false) {
        imageView?.image = IconCache.icon(for: node)
        textField?.stringValue = node.name
        let dimmed = node.isSynthetic || node.flags.contains(.unreadable) || node.flags.contains(.mountPoint)
        textField?.textColor = dimmed ? .secondaryLabelColor : .labelColor
        var tip = node.isSynthetic ? "Space reported as used by the volume that the scan could not see." : node.path
        if node.flags.contains(.unreadable) { tip += "\nCouldn't be read: grant Full Disk Access to include it." }
        if node.flags.contains(.mountPoint) { tip += "\nAnother volume is mounted here; it isn't included." }
        toolTip = tip
    }
}

final class TextCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TextCell")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ text: String, alignment: NSTextAlignment, secondary: Bool = false) {
        textField?.stringValue = text
        textField?.alignment = alignment
        textField?.textColor = secondary ? .secondaryLabelColor : .labelColor
    }
}

final class PercentCellView: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("PercentCell")
    var fraction: Double = 0 { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.identifier
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let track = bounds.insetBy(dx: 3, dy: 4)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()
        var fill = track
        fill.size.width = max(0, min(1, fraction)) * track.width
        if fill.width > 0.5 {
            NSColor.controlAccentColor.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: fill, xRadius: 3, yRadius: 3).fill()
        }
        let text = Format.percent(fraction) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: track.maxX - size.width - 4, y: bounds.midY - size.height / 2), withAttributes: attributes)
    }
}

extension NSTableView {
    func reuse<T: NSView>(_ identifier: NSUserInterfaceItemIdentifier, make: () -> T) -> T {
        (makeView(withIdentifier: identifier, owner: nil) as? T) ?? make()
    }

    @MainActor
    func cell(for column: Column, node: FileNode, parentSize: Int64?) -> NSView {
        switch column {
        case .name:
            let cell = reuse(NameCellView.identifier) { NameCellView() }
            cell.configure(node)
            return cell
        case .percent:
            let cell = reuse(PercentCellView.identifier) { PercentCellView() }
            if let parentSize { cell.fraction = parentSize > 0 ? Double(node.allocatedSize) / Double(parentSize) : 0 } else { cell.fraction = 1 }
            return cell
        default:
            let cell = reuse(TextCellView.identifier) { TextCellView() }
            switch column {
            case .size: cell.configure(Format.bytes(node.allocatedSize), alignment: .right)
            case .logical: cell.configure(Format.bytes(node.logicalSize), alignment: .right, secondary: true)
            case .files: cell.configure(node.isDirectory ? Format.count(node.fileCount) : "", alignment: .right, secondary: true)
            case .folders: cell.configure(node.isDirectory ? Format.count(node.folderCount) : "", alignment: .right, secondary: true)
            case .modified: cell.configure(Format.date(node.modifiedDate), alignment: .right, secondary: true)
            case .folder: cell.configure(node.parent?.path ?? "", alignment: .left, secondary: true)
            case .kind: cell.configure(node.fileExtension.isEmpty ? "—" : node.fileExtension, alignment: .left, secondary: true)
            default: break
            }
            return cell
        }
    }
}
