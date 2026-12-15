# DiskScanner

A WizTree-style disk space analyzer for macOS. Pick a volume, it walks every folder, then shows where the space went:

- **Tree View**: folders sorted by size with a % of parent bar, logical vs allocated size, file and folder counts, modified date.
- **File View**: every file on the volume sorted by size, with a name filter and sortable columns.
- **File Types**: space per extension. Select one to highlight only those files in the treemap.
- **Treemap**: cushion-shaded treemap coloured by file type. Hover to inspect, click to select, double-click to zoom into a folder, right-click for actions.
- **Actions** (right-click, toolbar or Item menu): Open, Reveal in Finder, Copy Path, Move to Trash (⌘⌫), Delete Immediately (⌥⌘⌫). Results update in place without a rescan.

## Build

```bash
./build.sh            # builds build/DiskScanner.app
./build.sh --install  # also copies it to /Applications
```

Requires Xcode command line tools (Swift 5.9+), macOS 14+.

## Full Disk Access

macOS hides some folders (Mail, Messages, Safari, other apps' containers) unless the app has Full Disk Access. Install to /Applications, then add DiskScanner under System Settings → Privacy & Security → Full Disk Access and rescan. The build is ad-hoc signed, so rebuilding may require granting access again.

Space the volume reports as used but the scan can't see (other APFS volumes such as VM and Preboot, local snapshots, SIP-protected folders) is shown as a grey `<Unscanned …>` block.

## How it's fast

The scanner calls `getattrlistbulk(2)` from a pool of worker threads, so one syscall returns names, types, sizes and mount status for a whole batch of directory entries. It doesn't cross into other mounted volumes. Hard-linked files are counted once.

`DiskScanner --scan <path>` prints a text summary without opening the UI.

## Safety

Volume roots, system folders (`/System`, `/Library`, `/Applications`, `/Users`, …) and your home folder's top-level folders are never offered for deletion. Permanent delete always asks for confirmation.
