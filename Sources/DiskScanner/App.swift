import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            Updater.shared.checkOnLaunchIfDue()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct DiskScannerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = ScanModel()
    @StateObject private var updater = Updater.shared

    var body: some Scene {
        Window("DiskScanner", id: "main") {
            ContentView()
                .environmentObject(model)
        }
        .defaultSize(width: 1280, height: 860)
        .commands {
            ScanCommands(model: model)
            UpdateCommands(updater: updater)
        }
    }
}

struct ScanCommands: Commands {
    @ObservedObject var model: ScanModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Scan Folder…") { model.chooseFolderAndScan() }
                .keyboardShortcut("o")
            Button("Rescan") { model.rescan() }
                .keyboardShortcut("r")
                .disabled(model.scanTargetPath == nil || model.isScanning)
            Button("Stop Scan") { model.cancelScan() }
                .keyboardShortcut(".")
                .disabled(!model.isScanning)
            Divider()
            Button("Back to Volumes") { model.closeResults() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(!model.hasResults && !model.isScanning)
        }
        CommandMenu("Item") {
            Button("Reveal in Finder") { model.reveal(model.selection) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selection.isEmpty)
            Button("Copy Path") { model.copyPaths(model.selection) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.selection.isEmpty)
            Divider()
            Button("Zoom Treemap to Selection") { if let node = model.primarySelection { model.zoom(into: node) } }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(model.primarySelection == nil)
            Button("Zoom Out") { model.zoomOut() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(model.treemapRoot?.parent == nil)
            Divider()
            Button("Move to Trash") { model.remove(model.selection, mode: .trash) }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(!model.canRemove(model.selection))
            Button("Delete Immediately…") { model.remove(model.selection, mode: .permanent) }
                .keyboardShortcut(.delete, modifiers: [.command, .option])
                .disabled(!model.canRemove(model.selection))
            Button("Move Folder Contents to Trash") { model.removeContents(of: model.selection, mode: .trash) }
                .disabled(!model.canRemoveContents(of: model.selection))
            Button("Delete Folder Contents Immediately…") { model.removeContents(of: model.selection, mode: .permanent) }
                .disabled(!model.canRemoveContents(of: model.selection))
            Divider()
            Button("Reset “Move to Trash” Confirmation") { UserDefaults.standard.removeObject(forKey: "SkipTrashConfirmation") }
        }
    }
}

struct UpdateCommands: Commands {
    @ObservedObject var updater: Updater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { updater.check(userInitiated: true) }
                .disabled(updater.isBusy)
            Toggle("Check for Updates Automatically", isOn: $updater.checksAutomatically)
        }
    }
}
