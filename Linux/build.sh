#!/bin/sh
set -eu
cd "$(dirname "$0")"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/DEBIAN" "$stage/usr/bin" "$stage/usr/share/applications" build
chmod 755 "$stage"
cat > "$stage/DEBIAN/control" <<EOF
Package: diskmap
Version: 0.1.0
Architecture: all
Maintainer: Diskmap <Darrrrl@users.noreply.github.com>
Depends: python3 (>= 3.10), python3-gi, python3-gi-cairo, gir1.2-gtk-3.0
Description: Visualize local disk usage with an interactive treemap
EOF
install -Dm755 diskmap.py "$stage/usr/share/diskmap/diskmap.py"
install -m644 scanner.py "$stage/usr/share/diskmap/"
ln -s ../share/diskmap/diskmap.py "$stage/usr/bin/diskmap"
cat > "$stage/usr/share/applications/diskmap.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Diskmap
Comment=Explore disk usage by folder
Exec=diskmap
Icon=drive-harddisk
Terminal=false
Categories=System;Filesystem;
EOF
dpkg-deb --root-owner-group -Zxz --build "$stage" build/diskmap_0.1.0_all.deb
