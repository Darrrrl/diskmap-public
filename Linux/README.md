# Diskmap for Linux Mint

Download [diskmap_0.1.0_all.deb](https://github.com/Darrrrl/diskmap-public/releases/download/linux-v0.1.0-preview/diskmap_0.1.0_all.deb) and open it in Mint’s package installer. Or run this from the download directory.

```sh
sudo apt install ./diskmap_0.1.0_all.deb
diskmap
```

Open **Diskmap** from the applications menu and choose **Scan folder**. Click a teal folder to zoom in or a purple file to inspect its size. **Up** returns to the parent. Search matches names below the current folder, including folders. The list shows up to 200 results by allocated size. **Show in Files** opens a directory in your file manager. Use **Rescan** to refresh the snapshot.

The preview is read-only. It has no built-in Trash, undo, project analysis or AI sharing. The map uses allocated file blocks and excludes directory metadata. Sparse files may occupy less space than their logical size. Shared blocks may count more than once. Hard links count once, under the first name encountered. Skips include extra links, symlinks, special files, inaccessible entries and other devices. Empty and zero-block files have no map area.

To uninstall, run `sudo apt remove diskmap`.

## Build and test

On Mint 21/22 with Python 3.10 or later, from the repository root, run the following commands. The package uses the distribution's GTK 3 bindings and Cairo.

```sh
Linux/build.sh
sudo apt install ./Linux/build/*.deb xvfb xauth
python3 Linux/test_scan.py
xvfb-run -a python3 -I Linux/smoke.py
```
