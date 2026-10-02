#!/usr/bin/env bash
#
# Build the Filen AppImage from the three local repos in this directory.
#
# The published npm packages are NOT used: @filen/sync (the engine) and @filen/web (the renderer) are
# built here and installed into filen-desktop, which is the whole point of this fork — otherwise the
# AppImage would ship upstream's code and none of the local changes.
#
# Dependencies are reinstalled per repo only when that repo's package-lock.json changed since its last
# successful install, so a rebuild loop costs nothing extra and a lockfile bump is never missed.
#
#   ./build-appimage.sh                  # host arch
#   FORCE_INSTALL=1 ./build-appimage.sh  # reinstall every repo (corrupted or hand-edited node_modules)
#   ARCH=arm64 ./build-appimage.sh       # cross-build (needs the matching electron/rclone downloads)
#
# Output: filen-desktop/prod/Filen_linux_<arch>.AppImage

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SYNC="$ROOT/filen-sync"
WEB="$ROOT/filen-web"
DESKTOP="$ROOT/filen-desktop"

step() { printf "\n\033[1m==> %s\033[0m\n" "$1"; }
die() { printf "\033[31merror: %s\033[0m\n" "$1" >&2; exit 1; }

case "${ARCH:-$(uname -m)}" in
	x86_64 | amd64 | x64) EB_ARCH="--x64" ;;
	aarch64 | arm64) EB_ARCH="--arm64" ;;
	*) die "unsupported arch: ${ARCH:-$(uname -m)}" ;;
esac

for dir in "$SYNC" "$WEB" "$DESKTOP"; do
	[ -d "$dir" ] || die "missing repo: $dir"
done

[ "$(node -p 'process.versions.node.split(".")[0]')" -ge 20 ] || die "node >= 20 required (electron-builder and the vite build both need it)"

# Which commits actually went into this build. The three repos carry several branches and it is not
# obvious from the AppImage which one it came from — print it before anything is spent.
step "Building from"
for dir in "$SYNC" "$WEB" "$DESKTOP"; do
	printf "    %-14s %s @ %s\n" "$(basename "$dir")" "$(git -C "$dir" branch --show-current)" "$(git -C "$dir" log -1 --format='%h %s')"
	[ -z "$(git -C "$dir" status --porcelain)" ] || printf "    %-14s \033[33m(uncommitted changes are included)\033[0m\n" ""
done

# Install a repo's dependencies unless they are already exactly what its lockfile asks for. The stamp holds
# the hash of the package-lock.json that produced the current node_modules, and lives INSIDE node_modules —
# so deleting that directory (or npm ci wiping it) invalidates the stamp with it, and there is no way to be
# left claiming an install that is no longer there. Written only after npm ci succeeds: an interrupted or
# failed install leaves the old stamp, whose hash cannot match, so the next run retries instead of building
# on a half-populated tree.
install_deps() {
	local dir="$1"
	local stamp="$dir/node_modules/.filenplus-install-stamp"
	local want

	want="$(sha256sum "$dir/package-lock.json" | cut -d " " -f 1)"

	if [ -z "${FORCE_INSTALL:-}" ] && [ -d "$dir/node_modules" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$want" ]; then
		echo "    lockfile unchanged since last install, skipping npm ci"

		return
	fi

	# ci over install: the lockfile is the point of a release build. It wipes node_modules, so the local
	# packages are grafted in afterwards, never before.
	#
	# --allow-git: npm >= 12 refuses git specs by default (supply-chain hardening). filen-web depends on
	# github:jimmywarting/native-file-system-adapter and filen-desktop pulls one too, both pinned to a commit
	# SHA in their lockfiles. The flag is passed per-install, not configured globally, so nothing outside this
	# build inherits it.
	(cd "$dir" && npm ci --allow-git=all --no-audit --no-fund) || die "npm ci failed in $dir"

	echo "$want" > "$stamp"
}

step "filen-sync — install + build"
install_deps "$SYNC"
(cd "$SYNC" && npm run build)

step "filen-desktop — install"
install_deps "$DESKTOP"

# Pack the two local packages and install the TARBALLS, not the directories. `npm install ../filen-sync`
# leaves a symlink into a working tree full of src/, tests/ and its own node_modules, which electron-builder
# then either follows into a multi-hundred-MB app or trips over. npm pack applies each package's own
# .npmignore, so what lands in node_modules is exactly what the published package would contain.
mkdir -p "$ROOT/tmp"
PACK_DIR="$(mktemp -d "$ROOT/tmp/pack.XXXXXX")"
trap 'rm -rf "$PACK_DIR"' EXIT

# --no-save: package.json keeps pointing at the registry versions, so a stray commit can never publish a
# file: dependency that only resolves on this machine.
graft() {
	local target="$1"
	shift

	(cd "$target" && npm install --no-save --no-audit --no-fund "$@")
}

step "filen-desktop — graft @filen/sync, compile"
SYNC_TGZ="$PACK_DIR/$(cd "$SYNC" && npm pack --silent --pack-destination "$PACK_DIR")"
graft "$DESKTOP" "$SYNC_TGZ"
# tsc emits the .d.ts that filen-web type-checks its window.desktopAPI calls against, so the desktop has
# to compile BEFORE the renderer — even though the renderer's bundle is what the desktop later packages.
(cd "$DESKTOP" && npm run build)

step "filen-web — install, graft @filen/sync + @filen/desktop, build"
install_deps "$WEB"
DESKTOP_TGZ="$PACK_DIR/$(cd "$DESKTOP" && npm pack --silent --pack-destination "$PACK_DIR")"
graft "$WEB" "$SYNC_TGZ" "$DESKTOP_TGZ"
(cd "$WEB" && npm run build)

# BOTH tarballs in one call, even though @filen/sync is already grafted above. npm re-resolves the whole
# tree on every install and a --no-save graft is not recorded anywhere, so installing @filen/web alone puts
# the REGISTRY @filen/sync back (it satisfies the ^ range in package.json and in @filen/web's own deps) and
# silently undoes the graft — the build then fails on the first local-only API.
step "filen-desktop — graft the built @filen/web bundle"
WEB_TGZ="$PACK_DIR/$(cd "$WEB" && npm pack --silent --pack-destination "$PACK_DIR")"
graft "$DESKTOP" "$SYNC_TGZ" "$WEB_TGZ"

[ -f "$DESKTOP/node_modules/@filen/web/dist/index.html" ] || die "@filen/web/dist is missing from the graft — the renderer would be a blank window"

# Cheap proof that the graft survived, rather than trusting npm's resolution: the installed engine's public
# types must be byte-identical to the ones just built here.
cmp -s "$SYNC/dist/index.d.ts" "$DESKTOP/node_modules/@filen/sync/dist/index.d.ts" ||
	die "node_modules/@filen/sync is not the local build — npm re-resolved it from the registry"

# rclone ships INSIDE the app (bin/rclone, unpacked from the asar). Without it the build still succeeds but
# the network drive, WebDAV and S3 never start — afterPack.js fails the build for exactly this reason.
step "filen-desktop — rclone binaries"
if [ -d "$DESKTOP/bin/rclone" ]; then
	echo "    already fetched, skipping (delete filen-desktop/bin/rclone to re-download)"
else
	(cd "$DESKTOP" && node build/rclone/fetch.mjs)
fi

# `npm run build:linux` would produce deb + rpm + zip + AppImage for x64 AND arm64 — minutes of packing for
# artifacts nobody asked for. electron-builder is called directly for the one target instead.
# ponytail: host arch only; pass ARCH=arm64 (or add a second --arm64 run) when a release needs both.
# No second `npm run build`: the compile above already produced dist/, desktop sources have not changed
# since, and nothing it compiles imports the renderer bundle grafted in between. Only prod/ is cleared,
# so a stale artifact from an earlier run cannot be mistaken for this one.
step "filen-desktop — package AppImage"
(
	cd "$DESKTOP"
	rm -rf prod
	npx --no-install electron-builder -l AppImage "$EB_ARCH" --publish never
)

# electron-builder returns BEFORE the AppImage is fully on disk: the runtime + squashfs payload are
# concatenated by a child that outlives it, and the executable bit is set last. Reporting "Done" right after
# it returns is how a 353 MB artifact gets listed as 354 KB - and how anything consuming the file straight
# after this script could pick up a truncated one. Wait for the size to stop moving AND the bit to appear.
step "filen-desktop - waiting for the artifact"
APPIMAGE="$(find "$DESKTOP/prod" -maxdepth 1 -name "*.AppImage" | head -n 1)"
[ -n "$APPIMAGE" ] || die "electron-builder produced no AppImage"

previous=-1
settled=""

for _ in $(seq 1 120); do
	size="$(stat -c %s "$APPIMAGE" 2>/dev/null || echo 0)"

	if [ -x "$APPIMAGE" ] && [ "$size" -gt 0 ] && [ "$size" = "$previous" ]; then
		settled="yes"

		break
	fi

	previous="$size"

	sleep 1
done

[ -n "$settled" ] || die "the AppImage was still being written after 2 minutes: $APPIMAGE"

# A settled file can still carry a short app.asar: electron-builder sealed one while the asar's tail was not on
# disk yet, so the archive lacked its last entry (package.json) and the app exited 1 at launch without a word.
# Compare the packed asar with the linux-unpacked one it was made from. Extraction needs no FUSE, but the
# AppImage has to run on this host, so a cross-build skips it.
step "filen-desktop - verifying the packed app.asar"
if [ "${ARCH:-$(uname -m)}" = "$(uname -m)" ]; then
	(cd "$PACK_DIR" && "$APPIMAGE" --appimage-extract resources/app.asar >/dev/null)
	cmp -s "$PACK_DIR/squashfs-root/resources/app.asar" "$DESKTOP/prod/linux-unpacked/resources/app.asar" ||
		die "the AppImage's app.asar differs from prod/linux-unpacked (packed before it was fully written) - rerun the build"
	echo "    identical to prod/linux-unpacked"
else
	echo "    cross-build, skipped (the AppImage cannot run on this host)"
fi

step "Done"
ls -lh "$APPIMAGE"
