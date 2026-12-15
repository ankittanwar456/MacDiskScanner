# DiskScanner

A WizTree-style disk space analyzer for macOS. Pick a volume, it walks every folder, then shows where the space went:

- **Tree View**: folders sorted by size with a % of parent bar, logical vs allocated size, file and folder counts, modified date.
- **File View**: every file on the volume sorted by size, with a name filter and sortable columns.
- **File Types**: space per extension. Select one to highlight only those files in the treemap.
- **Treemap**: cushion-shaded treemap coloured by file type. Hover to inspect, click to select, double-click to zoom into a folder, right-click for actions.
- **Actions** (right-click, toolbar or Item menu): Open, Reveal in Finder, Copy Path, Move to Trash (⌘⌫), Delete Immediately (⌥⌘⌫), and Move/Delete Folder Contents to empty a folder but keep it. Results update in place without a rescan.

## Build

```bash
./build.sh            # builds build/DiskScanner.app
./build.sh --install  # also copies it to /Applications
```

Requires Xcode command line tools (Swift 5.9+), macOS 14+.

## Updates and releases

The app checks this repo's latest GitHub release once a day (toggle it under DiskScanner → Check for Updates Automatically, or check by hand with Check for Updates…). When a newer version exists it offers to download it, verifies the SHA-256 GitHub publishes for the download, replaces itself in place and relaunches.

To publish a release:

```bash
scripts/release.sh 1.2.0
```

That bumps `VERSION`, commits, tags `v1.2.0` and pushes. The [Release workflow](.github/workflows/release.yml) then builds the app on a macOS runner and attaches `DiskScanner.zip` to a GitHub release, which installed copies pick up.

GitHub's Apple Silicon runners are sometimes short on capacity, and a queued job can be dropped with "The job was not acquired by Runner". To retry, push the same tag again:

```bash
git push origin :refs/tags/v1.2.0 && git push origin v1.2.0
```

## Full Disk Access

macOS hides some folders (Mail, Messages, Safari, other apps' containers) unless the app has Full Disk Access. Install to /Applications, then add DiskScanner under System Settings → Privacy & Security → Full Disk Access and rescan. The build is ad-hoc signed, so after a rebuild or an update macOS may stop honouring the grant: switch DiskScanner off and on again in that list.

Space the volume reports as used but the scan can't see (other APFS volumes such as VM and Preboot, local snapshots, SIP-protected folders) is shown as a grey `<Unscanned …>` block.

## How it's fast

The scanner calls `getattrlistbulk(2)` from a pool of worker threads, so one syscall returns names, types, sizes and mount status for a whole batch of directory entries. It doesn't cross into other mounted volumes. Hard-linked files are counted once.

`DiskScanner --scan <path>` prints a text summary without opening the UI.

## Safety

Volume roots, system folders (`/System`, `/Library`, `/Applications`, `/Users`, …) and your home folder's top-level folders are never offered for deletion. Emptying a folder works on your personal folders (Downloads, Desktop, Documents…) but never on volume roots, system folders or your home folder. Permanent delete and emptying a folder always ask for confirmation.
