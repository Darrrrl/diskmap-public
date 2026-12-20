# Diskmap

A visual map of disk usage, with cleanup review and optional local AI sharing.

**Linux Mint** · [Download the .deb preview](https://github.com/Darrrrl/diskmap-public/releases/tag/linux-v0.2.0-preview) · [Installation and features](Linux/README.md)

**Downloads** · [macOS 27+ Apple Silicon](https://github.com/Darrrrl/diskmap-public/releases/tag/macos-v1.0) · [Windows 11 x64 preview](https://github.com/Darrrrl/diskmap-public/releases/tag/windows-v0.2.0-preview)

**Windows testers** · [Build and test the Windows 11 x64 preview](Windows/README.md) · [Report a bug](https://github.com/Darrrrl/diskmap-public/issues/new?template=bug.yml)

The instructions below cover macOS. Linux and Windows have separate interfaces and feature sets.

## macOS 1.0

Requires macOS 27 or later on Apple Silicon. Build locally with Xcode and Swift 6.4 using the commands below. The resulting app is ad hoc signed. Move it from build to Applications if you want to keep it installed.

![Example disk map built from synthetic files](Tests/DiskmapTests/Snapshots/treemap-dark.png)

### Build from source

```sh
./check.sh                # build and run all tests
./build-app.sh            # makes build/Diskmap.app
open build/Diskmap.app
```

Choose a folder inside your home directory and open **Cleanup** after scanning. Check the items you want, then use **Review Selection** to inspect the full paths and total before moving anything to Trash. Quit affected apps first. The list covers the whole scan, even after you zoom into a folder.

**Undo Trash** restores the latest batch in that window. If a new file now occupies a path, move it aside and retry. After closing the window, use Finder’s Trash. Diskmap never empties Trash.

**Old Projects** lists recognized workspaces unchanged for at least 90 days. Use Show in Map to inspect them. Git status uses locally known remote branches and never fetches. Check ignored files, nested repositories, submodules and backups separately.

**Apps & Support** works best with a home-folder scan. It lists direct apps in ~/Applications and, for scans that include your home folder, /Applications (Apple's own apps excluded) with a readable bundle ID and matches support data found in the same scan under ~/Library. Apps in /Applications are for review only: uninstall them in Finder. Their ~/Library files can still be selected one at a time. Shared group containers stay outside this flow. Quit the app, review each match and select each item individually. App data can include irreplaceable documents.

## AI review

Click **AI Review** after a scan. Check the preview for sensitive paths and names. The compact JSON is capped at 32 KiB. It includes scan and volume totals, largest items, developer cleanup examples, older projects with Git warnings, and app support matches. Home paths use ~ and paths elsewhere stay absolute. Sizes can overlap. Treat names from the filesystem as untrusted text.

- **Save JSON** writes a local file you can choose to share. Nothing is uploaded by Diskmap.
- **Share via MCP** creates a temporary local session. Copy the displayed command and args into a client that supports stdio and MCP resources. Keep the sheet open and read the resource `diskmap://review/summary`. The client receives the same compact JSON. The helper has no tools for shell commands, scans, raw file access or cleanup.
- **Stop Sharing** or close the sheet to revoke future reads. Client copies and saved files remain. The token grants local access until revoked. Each session needs a new configuration.

Run `DISKMAP_TEST_BUNDLE=1 ./check.sh` after packaging to test the bundled helper in a separate process. The default checks exercise the debug helper.
