import AppKit
import SwiftUI

/// Routes Delete shortcuts, Return and context menus from a table to the model.
final class NodeTableBehavior {
    weak var model: ScanModel?
    var selectedNodes: () -> [FileNode] = { [] }
    var nodeAtRow: (Int) -> FileNode? = { _ in nil }

    @MainActor
    func handleKey(_ event: NSEvent, in table: NSTableView) -> Bool {
        guard let model else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 51 && flags.contains(.command) {
            model.remove(selectedNodes(), mode: flags.contains(.option) ? .permanent : .trash)
            return true
        }
        return false
    }

    @MainActor
    func menu(for event: NSEvent, in table: NSTableView) -> NSMenu? {
        guard let model else { return nil }
        let row = table.row(at: table.convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        if !table.selectedRowIndexes.contains(row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return NodeMenu.build(for: selectedNodes(), model: model)
    }
}

final class NodeOutlineView: NSOutlineView {
    let behavior = NodeTableBehavior()

    override func keyDown(with event: NSEvent) {
        let handled = MainActor.assumeIsolated { behavior.handleKey(event, in: self) }
        if !handled { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        MainActor.assumeIsolated { behavior.menu(for: event, in: self) }
    }
}

final class NodeTableView: NSTableView {
    let behavior = NodeTableBehavior()

    override func keyDown(with event: NSEvent) {
        let handled = MainActor.assumeIsolated { behavior.handleKey(event, in: self) }
        if !handled { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        MainActor.assumeIsolated { behavior.menu(for: event, in: self) }
    }
}

private func makeScrollView(for table: NSTableView) -> NSScrollView {
    table.usesAlternatingRowBackgroundColors = true
    table.allowsMultipleSelection = true
    table.columnAutoresizingStyle = .noColumnAutoresizing
    table.style = .fullWidth
    table.rowHeight = 20
    table.intercellSpacing = NSSize(width: 6, height: 2)
    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    return scroll
}

// MARK: - Tree view

@MainActor
final class TreeOutlineController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let model: ScanModel
    let outline = NodeOutlineView()
    private(set) var scrollView: NSScrollView!
    private var root: FileNode?
    private var revision = -1
    private var sortColumn: Column = .size
    private var ascending = false
    private var sortedChildren: [ObjectIdentifier: [FileNode]] = [:]
    private var applyingModelSelection = false

    init(model: ScanModel) {
        self.model = model
        super.init()
        let columns: [Column] = [.name, .percent, .size, .logical, .files, .folders, .modified]
        for column in columns {
            let tableColumn = column.makeTableColumn(defaultAscending: column == .name)
            outline.addTableColumn(tableColumn)
            if column == .name { outline.outlineTableColumn = tableColumn }
        }
        outline.sortDescriptors = [NSSortDescriptor(key: Column.size.rawValue, ascending: false)]
        outline.autosaveName = "TreeOutline"
        outline.autosaveTableColumns = true
        outline.indentationPerLevel = 14
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.behavior.model = model
        outline.behavior.selectedNodes = { [weak self] in self?.selectedNodes() ?? [] }
        scrollView = makeScrollView(for: outline)
    }

    func update() {
        if model.root !== root || model.revision != revision {
            let rootChanged = model.root !== root
            root = model.root
            revision = model.revision
            sortedChildren = [:]
            applyingModelSelection = true
            outline.reloadData()
            if rootChanged, let root { outline.expandItem(root) }
            applyingModelSelection = false
            reveal(model.selection)
        }
        if model.selectionSource != .tree, model.selection != selectedNodes() {
            reveal(model.selection)
        }
    }

    private func selectedNodes() -> [FileNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? FileNode }
    }

    private func reveal(_ nodes: [FileNode]) {
        applyingModelSelection = true
        defer { applyingModelSelection = false }
        var rows = IndexSet()
        for node in nodes {
            for ancestor in node.ancestors.reversed() where !outline.isItemExpanded(ancestor) {
                outline.expandItem(ancestor)
            }
            let row = outline.row(forItem: node)
            if row >= 0 { rows.insert(row) }
        }
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        if let first = rows.first { outline.scrollRowToVisible(first) }
    }

    private func children(of node: FileNode) -> [FileNode] {
        if sortColumn == .size || sortColumn == .percent, !ascending { return node.children }
        let key = ObjectIdentifier(node)
        if let cached = sortedChildren[key] { return cached }
        let column = sortColumn, ascending = ascending
        let sorted = node.children.sorted { Column.compare($0, $1, by: column, ascending: ascending) }
        sortedChildren[key] = sorted
        return sorted
    }

    @objc private func doubleClicked() {
        guard let node = outline.item(atRow: outline.clickedRow) as? FileNode else { return }
        if node.isDirectory && !node.children.isEmpty {
            outline.isItemExpanded(node) ? outline.collapseItem(node) : outline.expandItem(node)
        } else {
            model.reveal([node])
        }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? FileNode else { return root == nil ? 0 : 1 }
        return children(of: node).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? FileNode else { return root! }
        return children(of: node)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? FileNode else { return false }
        return node.isDirectory && !node.children.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode, let id = tableColumn?.identifier.rawValue, let column = Column(rawValue: id) else { return nil }
        return outlineView.cell(for: column, node: node, parentSize: node.parent?.allocatedSize)
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = outlineView.sortDescriptors.first, let column = Column(rawValue: descriptor.key ?? "") else { return }
        sortColumn = column
        ascending = descriptor.ascending
        sortedChildren = [:]
        let selected = selectedNodes()
        outlineView.reloadData()
        reveal(selected)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !applyingModelSelection else { return }
        model.select(selectedNodes(), from: .tree)
    }
}

struct TreeBrowserView: NSViewRepresentable {
    @ObservedObject var model: ScanModel

    func makeCoordinator() -> TreeOutlineController { TreeOutlineController(model: model) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update() }
}

// MARK: - File view

@MainActor
final class FileTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let model: ScanModel
    let table = NodeTableView()
    private(set) var scrollView: NSScrollView!
    private var rows: [FileNode] = []
    private var source: [FileNode] = []
    private var revision = -1
    private var query = ""
    private var sortColumn: Column = .size
    private var ascending = false
    private var job = 0
    private var applyingModelSelection = false
    var onCountChange: ((Int) -> Void)?

    init(model: ScanModel) {
        self.model = model
        super.init()
        for column in [Column.name, .size, .logical, .kind, .modified, .folder] {
            table.addTableColumn(column.makeTableColumn(defaultAscending: column == .name || column == .folder || column == .kind))
        }
        table.sortDescriptors = [NSSortDescriptor(key: Column.size.rawValue, ascending: false)]
        table.autosaveName = "FileTable"
        table.autosaveTableColumns = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.behavior.model = model
        table.behavior.selectedNodes = { [weak self] in self?.selectedNodes() ?? [] }
        scrollView = makeScrollView(for: table)
    }

    func update(query newQuery: String) {
        if model.revision != revision || newQuery != query {
            revision = model.revision
            query = newQuery
            source = model.filesBySize
            refilter()
        }
        if model.selectionSource != .files, model.selection != selectedNodes() {
            selectRows(for: model.selection)
        }
    }

    private func selectedNodes() -> [FileNode] {
        table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0] : nil }
    }

    private func selectRows(for nodes: [FileNode]) {
        let wanted = Set(nodes.filter { !$0.isDirectory })
        applyingModelSelection = true
        defer { applyingModelSelection = false }
        guard !wanted.isEmpty else { table.deselectAll(nil); return }
        var indexes = IndexSet()
        // Large files sit near the top, so this scan usually stops early.
        for (index, node) in rows.enumerated() where wanted.contains(node) {
            indexes.insert(index)
            if indexes.count == wanted.count { break }
        }
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        if let first = indexes.first { table.scrollRowToVisible(first) }
    }

    private func refilter() {
        job += 1
        let currentJob = job
        let base = source
        let keepAlive = model.root
        let needle = query.trimmingCharacters(in: .whitespaces)
        let column = sortColumn, ascending = ascending
        DispatchQueue.global(qos: .userInitiated).async {
            var result = needle.isEmpty ? base : base.filter { $0.name.localizedCaseInsensitiveContains(needle) }
            if !(column == .size && !ascending) {
                result.sort { Column.compare($0, $1, by: column, ascending: ascending) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    _ = keepAlive
                    guard currentJob == self.job else { return }
                    self.applyingModelSelection = true
                    self.rows = result
                    self.table.reloadData()
                    self.applyingModelSelection = false
                    self.onCountChange?(result.count)
                    self.selectRows(for: self.model.selection)
                }
            }
        }
    }

    @objc private func doubleClicked() {
        let row = table.clickedRow
        guard row >= 0, row < rows.count else { return }
        model.reveal([rows[row]])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < rows.count, let id = tableColumn?.identifier.rawValue, let column = Column(rawValue: id) else { return nil }
        return tableView.cell(for: column, node: rows[row], parentSize: nil)
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first, let column = Column(rawValue: descriptor.key ?? "") else { return }
        sortColumn = column
        ascending = descriptor.ascending
        refilter()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applyingModelSelection else { return }
        model.select(selectedNodes(), from: .files)
    }
}

struct FileBrowserView: NSViewRepresentable {
    @ObservedObject var model: ScanModel
    var query: String
    @Binding var matchCount: Int

    func makeCoordinator() -> FileTableController {
        let controller = FileTableController(model: model)
        return controller
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.onCountChange = { count in matchCount = count }
        return context.coordinator.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update(query: query) }
}
