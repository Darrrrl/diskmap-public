# Diskmap for Linux Mint

Download [diskmap_0.2.0_all.deb](https://github.com/Darrrrl/diskmap-public/releases/download/linux-v0.2.0-preview/diskmap_0.2.0_all.deb) and open it in Mint’s package installer. Or run this from the download directory.

```sh
sudo apt install ./diskmap_0.2.0_all.deb
diskmap
```

Open **Diskmap** from the applications menu and choose **Scan folder**. Click a teal folder to zoom in or a purple file to inspect its size. **Up** returns to the parent. Search matches names below the current folder, including folders. The list shows up to 200 results by allocated size. **Show in Files** opens a directory in your file manager. Use **Rescan** to refresh the snapshot.

The three menus above the map filter the list by kind, size and age.

**Clean up** looks for folders that your tools can rebuild: `node_modules`, Rust `target`, .NET `bin` and `obj`, Gradle `build`, Python `__pycache__`, the npm download cache and folders in `~/.cache`. It also lists projects unchanged for 90 days, with a warning about uncommitted or unpushed Git work. Nothing is selected for you. A second list shows every folder before anything moves. Old projects, AI model folders, anything outside your home folder and folders that Git tracks stay where they are.

Folders move to your normal Trash. **Undo** puts them back while Diskmap is open, and never overwrites anything. After that, restore them from the Trash in your file manager. Folders on another drive than your home folder are refused. Git checks work offline and need `git` installed.

There is no AI sharing and no list of app leftovers on Linux. The map uses allocated file blocks and excludes directory metadata. Sparse files may occupy less space than their logical size. Shared blocks may count more than once. Hard links count once, under the first name encountered. Skips include extra links, symlinks, special files, inaccessible entries and other devices. Empty and zero-block files have no map area.

To uninstall, run `sudo apt remove diskmap`.

## Build and test

On Mint 21/22 with Python 3.10 or later, from the repository root, run the following commands. The package uses the distribution's GTK 3 bindings and Cairo.

```sh
Linux/build.sh
sudo apt install ./Linux/build/*.deb xvfb xauth
python3 Linux/test_scan.py
python3 Linux/test_cleanup.py
xvfb-run -a python3 -I Linux/smoke.py
```
