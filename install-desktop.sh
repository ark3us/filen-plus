#!/usr/bin/env bash
#
# Register the built AppImage as a "Filen Plus" application entry (KDE/GNOME menu, launcher, taskbar).
#
#   ./install-desktop.sh                    # use filen-desktop/prod/*.AppImage
#   ./install-desktop.sh /path/to.AppImage  # use a specific one
#   ./install-desktop.sh --remove           # drop the entry
#
# The entry points AT the file in prod/ instead of copying it: build-appimage.sh clears prod/ and rewrites
# the same filename, so a rebuild is picked up with no reinstall. Moving the repo breaks it — rerun this.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENTRY="${XDG_DATA_HOME:-$HOME/.local/share}/applications/filen-plus.desktop"

die() { printf "\033[31merror: %s\033[0m\n" "$1" >&2; exit 1; }

refresh() { command -v update-desktop-database >/dev/null && update-desktop-database "$(dirname "$ENTRY")" || true; }

if [ "${1:-}" = "--remove" ]; then
	rm -f "$ENTRY"
	refresh
	echo "removed $ENTRY"
	exit 0
fi

APPIMAGE="${1:-$(find "$ROOT/filen-desktop/prod" -maxdepth 1 -name "*.AppImage" 2>/dev/null | head -n 1)}"
[ -n "$APPIMAGE" ] && [ -f "$APPIMAGE" ] || die "no AppImage found — run ./build-appimage.sh first, or pass the path"
APPIMAGE="$(cd "$(dirname "$APPIMAGE")" && pwd)/$(basename "$APPIMAGE")"
chmod +x "$APPIMAGE"

# StartupWMClass=Filen: Electron reports the executableName from package.json as its WM_CLASS. Without the
# match, KDE shows a second, generic taskbar icon next to the launcher instead of reusing it.
mkdir -p "$(dirname "$ENTRY")"
cat > "$ENTRY" <<EOF
[Desktop Entry]
Type=Application
Name=Filen Plus
Comment=Filen Desktop Client (local build)
Exec="$APPIMAGE" %U
Icon=$ROOT/filen-desktop/build/icons/png/512x512.png
Terminal=false
Categories=Network;FileTransfer;
StartupWMClass=Filen
EOF

refresh

echo "installed $ENTRY -> $APPIMAGE"
