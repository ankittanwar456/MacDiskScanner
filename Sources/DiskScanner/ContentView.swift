import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: ScanModel

    var body: some View {
        Group {
            if model.isScanning {
                ScanningView()
            } else if model.hasResults {
                ResultsView()
            } else {
                StartView()
            }
        }
        .frame(minWidth: 960, minHeight: 640)
        .toolbar { MainToolbar() }
        .navigationTitle(model.scanTargetPath.map { "DiskScanner — \($0)" } ?? "DiskScanner")
        .onAppear {
            if let flag = CommandLine.arguments.firstIndex(of: "--open"), CommandLine.arguments.count > flag + 1, !model.hasResults {
                model.scan(path: CommandLine.arguments[flag + 1])
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !model.hasResults && !model.isScanning { model.refreshVolumes() }
            model.hasFullDiskAccess = Permissions.hasFullDiskAccess
        }
    }
}

struct MainToolbar: ToolbarContent {
    @EnvironmentObject var model: ScanModel

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Menu {
                ForEach(model.volumes) { volume in
                    Button {
                        model.scan(path: volume.path)
                    } label: {
                        Label("\(volume.name)  (\(Format.bytes(volume.usedCapacity)) used)", systemImage: volume.path == "/" ? "internaldrive" : "externaldrive")
                    }
                }
                Divider()
                Button("Choose Folder…") { model.chooseFolderAndScan() }
                Button("Refresh Volume List") { model.refreshVolumes() }
            } label: {
                Label("Scan Volume", systemImage: "internaldrive")
            }
            .help("Pick a volume to scan")
            .disabled(model.isScanning)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isScanning {
                Button { model.cancelScan() } label: { Label("Stop", systemImage: "stop.fill") }
            } else if model.hasResults {
                Button { model.rescan() } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                    .help("Scan the same location again (⌘R)")
                Button {
                    model.remove(model.selection, mode: .trash)
                } label: { Label("Move to Trash", systemImage: "trash") }
                    .help("Move the selected items to the Trash (⌘⌫)")
                    .disabled(!model.canRemove(model.selection))
                Button { model.closeResults() } label: { Label("Volumes", systemImage: "square.grid.2x2") }
                    .help("Back to the volume list")
            }
        }
    }
}

// MARK: - Start

struct StartView: View {
    @EnvironmentObject var model: ScanModel
    private let columns = [GridItem(.adaptive(minimum: 280, maximum: 360), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Choose a volume to scan").font(.largeTitle.weight(.semibold))
                    Text("DiskScanner reads every folder on the volume, then shows where the space went as a tree, a file list and a treemap.")
                        .foregroundStyle(.secondary)
                }
                if !model.hasFullDiskAccess { FullDiskAccessBanner() }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(model.volumes) { volume in VolumeCard(volume: volume) }
                    Button { model.chooseFolderAndScan() } label: {
                        VStack(spacing: 10) {
                            Image(systemName: "folder.badge.plus").font(.system(size: 30))
                            Text("Scan a Folder…").font(.headline)
                        }
                        .frame(maxWidth: .infinity, minHeight: 150)
                        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6])).foregroundStyle(.tertiary))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(28)
        }
    }
}

struct VolumeCard: View {
    @EnvironmentObject var model: ScanModel
    let volume: VolumeInfo

    var body: some View {
        Button { model.scan(path: volume.path) } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(nsImage: volume.icon).resizable().frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(volume.name).font(.headline).lineLimit(1)
                        Text("\(volume.kindDescription) · \(volume.path)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                }
                CapacityBar(fraction: volume.usedFraction)
                HStack {
                    Text("\(Format.bytes(volume.usedCapacity)) used").font(.callout.weight(.medium))
                    Spacer()
                    Text("\(Format.bytes(volume.availableCapacity)) free of \(Format.bytes(volume.totalCapacity))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Scan \(volume.name)")
    }
}

struct CapacityBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule()
                    .fill(fraction > 0.9 ? Color.red : fraction > 0.75 ? Color.orange : Color.accentColor)
                    .frame(width: max(4, proxy.size.width * min(1, fraction)))
            }
        }
        .frame(height: 8)
    }
}

struct FullDiskAccessBanner: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Full Disk Access is off").font(.headline)
                Text("Without it, macOS hides Mail, Messages, Safari data, other apps' containers and Time Machine folders from the scan. Turn on DiskScanner in System Settings, then rescan.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open Settings…") { Permissions.openFullDiskAccessSettings() }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }
}

// MARK: - Scanning

struct ScanningView: View {
    @EnvironmentObject var model: ScanModel

    var body: some View {
        VStack(spacing: 22) {
            ProgressView().controlSize(.large)
            VStack(spacing: 6) {
                Text("Scanning \(model.scanVolume?.path == model.scanTargetPath ? model.scanVolume?.name ?? "" : model.scanTargetPath ?? "")…")
                    .font(.title2.weight(.semibold))
                Text(model.scanTargetPath ?? "").font(.callout).foregroundStyle(.secondary)
            }
            if let volume = model.scanVolume, volume.path == model.scanTargetPath, volume.usedCapacity > 0 {
                ProgressView(value: min(1, Double(model.progress.allocatedBytes) / Double(volume.usedCapacity)))
                    .frame(width: 360)
            }
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 6) {
                GridRow { Text("Files").foregroundStyle(.secondary); Text(Format.count(model.progress.files)).monospacedDigit() }
                GridRow { Text("Folders").foregroundStyle(.secondary); Text(Format.count(model.progress.folders)).monospacedDigit() }
                GridRow { Text("Size found").foregroundStyle(.secondary); Text(Format.bytes(model.progress.allocatedBytes)).monospacedDigit() }
                if let start = model.scanStartedAt {
                    GridRow {
                        Text("Elapsed").foregroundStyle(.secondary)
                        TimelineView(.periodic(from: start, by: 0.5)) { context in
                            Text(Format.duration(context.date.timeIntervalSince(start))).monospacedDigit()
                        }
                    }
                }
            }
            .font(.body)
            Button("Stop") { model.cancelScan() }.keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Results

struct ResultsView: View {
    @EnvironmentObject var model: ScanModel

    var body: some View {
        VStack(spacing: 0) {
            SummaryBar()
            Divider()
            VSplitView {
                HSplitView {
                    BrowserPane().frame(minWidth: 480, maxWidth: .infinity)
                    ExtensionsPanel().frame(minWidth: 240, idealWidth: 300, maxWidth: 460)
                }
                .frame(minHeight: 180, idealHeight: 330)
                TreemapPane().frame(minHeight: 180, idealHeight: 360)
            }
            Divider()
            StatusBar(hover: model.hover)
        }
    }
}

struct SummaryBar: View {
    @EnvironmentObject var model: ScanModel

    var body: some View {
        HStack(spacing: 18) {
            if let root = model.root {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.scanVolume?.path == root.name ? model.scanVolume?.name ?? root.name : root.name)
                        .font(.headline).lineLimit(1)
                    Text("\(Format.count(root.fileCount)) files · \(Format.count(root.folderCount)) folders · scanned in \(Format.duration(model.scanDuration))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let volume = model.scanVolume {
                    VStack(alignment: .leading, spacing: 4) {
                        CapacityBar(fraction: volume.usedFraction).frame(width: 220)
                        Text("\(Format.bytes(volume.usedCapacity)) used · \(Format.bytes(volume.availableCapacity)) free · \(Format.bytes(volume.totalCapacity)) total")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.isRemoving {
                    ProgressView().controlSize(.small)
                    Text("Removing…").font(.caption).foregroundStyle(.secondary)
                }
                if model.lastProgress.unreadable > 0 || !model.hasFullDiskAccess {
                    Button {
                        Permissions.openFullDiskAccessSettings()
                    } label: {
                        Label(model.lastProgress.unreadable > 0 ? "\(Format.count(model.lastProgress.unreadable)) folders not readable" : "Full Disk Access off",
                              systemImage: "exclamationmark.triangle")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.orange)
                    .help("Grant Full Disk Access in System Settings, then rescan to include protected folders.")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct BrowserPane: View {
    @EnvironmentObject var model: ScanModel
    @State private var query = ""
    @State private var matchCount = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $model.browserMode) {
                    ForEach(BrowserMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if model.browserMode == .files {
                    Text("\(Format.count(Int64(matchCount))) files").font(.caption).foregroundStyle(.secondary)
                    TextField("Filter by name", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            switch model.browserMode {
            case .tree: TreeBrowserView(model: model)
            case .files: FileBrowserView(model: model, query: query, matchCount: $matchCount)
            }
        }
    }
}

struct ExtensionsPanel: View {
    @EnvironmentObject var model: ScanModel

    private var total: Int64 { max(1, model.root?.allocatedSize ?? 1) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("File Types").font(.headline)
                Spacer()
                if model.highlightedExtension != nil {
                    Button("Show All") { model.highlightedExtension = nil }.buttonStyle(.link).font(.caption)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            Divider()
            Table(model.extensions, selection: $model.highlightedExtension) {
                TableColumn("Type") { stat in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(color(for: stat.ext)).frame(width: 12, height: 12)
                        Text(stat.displayName).lineLimit(1)
                    }
                }
                .width(min: 80, ideal: 110)
                TableColumn("Size") { stat in
                    Text(Format.bytes(stat.allocatedSize)).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 60, ideal: 80)
                TableColumn("%") { stat in
                    Text(Format.percent(Double(stat.allocatedSize) / Double(total))).monospacedDigit().foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 44, ideal: 56)
                TableColumn("Files") { stat in
                    Text(Format.count(stat.fileCount)).monospacedDigit().foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 44, ideal: 64)
            }
        }
    }

    private func color(for ext: String) -> Color {
        let rgb = model.extensionColors[ext] ?? .gray
        return Color(red: rgb.r / 255, green: rgb.g / 255, blue: rgb.b / 255)
    }
}

struct TreemapPane: View {
    @EnvironmentObject var model: ScanModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { model.zoomOut() } label: { Image(systemName: "arrow.up") }
                    .disabled(model.treemapRoot?.parent == nil)
                    .help("Zoom out one level (⌘↑)")
                Button { model.zoomToTop() } label: { Image(systemName: "house") }
                    .disabled(model.treemapRoot === model.root)
                    .help("Show the whole scan")
                Breadcrumbs()
                Spacer()
                if let ext = model.highlightedExtension {
                    Text("Highlighting \(ext.isEmpty ? "files without an extension" : "." + ext)").font(.caption).foregroundStyle(.secondary)
                }
                Text("Double-click to zoom · right-click for actions").font(.caption).foregroundStyle(.tertiary)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10)
            .frame(height: 30)
            TreemapView(model: model)
        }
    }
}

struct Breadcrumbs: View {
    @EnvironmentObject var model: ScanModel

    var body: some View {
        if let current = model.treemapRoot {
            let chain = Array((current.ancestors.reversed() + [current]).suffix(6))
            HStack(spacing: 2) {
                ForEach(Array(chain.enumerated()), id: \.offset) { index, node in
                    if index > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                    Button(node.parent == nil ? (model.scanVolume?.path == node.name ? model.scanVolume?.name ?? node.name : node.name) : node.name) {
                        model.treemapRoot = node
                    }
                    .font(.caption.weight(node === current ? .semibold : .regular))
                    .lineLimit(1)
                }
                Text("· \(Format.bytes(current.allocatedSize))").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct StatusBar: View {
    @ObservedObject var hover: HoverState
    @EnvironmentObject var model: ScanModel

    var body: some View {
        HStack(spacing: 8) {
            if let node = hover.node ?? model.primarySelection {
                Image(nsImage: IconCache.icon(for: node))
                Text(node.isSynthetic ? node.name : node.path).lineLimit(1).truncationMode(.middle)
                Spacer()
                if node.isDirectory {
                    Text("\(Format.count(node.fileCount)) files").foregroundStyle(.secondary)
                }
                Text(Format.bytes(node.allocatedSize)).monospacedDigit().fontWeight(.medium)
                if let root = model.root, root.allocatedSize > 0 {
                    Text(Format.percent(Double(node.allocatedSize) / Double(root.allocatedSize)) + " of scan").foregroundStyle(.secondary)
                }
            } else {
                Text("Hover over the treemap to inspect files").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .frame(height: 26)
    }
}
