# Filen Plus

A Linux AppImage of the [Filen](https://filen.io) desktop client, built from three forks instead of the
published npm packages:

| Repo                                                     | Role                                    |
| -------------------------------------------------------- | --------------------------------------- |
| [ark3us/filen-sync](https://github.com/ark3us/filen-sync)       | `@filen/sync` — the sync engine   |
| [ark3us/filen-web](https://github.com/ark3us/filen-web)         | `@filen/web` — the renderer       |
| [ark3us/filen-desktop](https://github.com/ark3us/filen-desktop) | `@filen/desktop` — the Electron shell |

Building against the registry versions would ship upstream's code and none of the fork changes, so
`build-appimage.sh` builds `@filen/sync` and `@filen/web` locally and grafts the resulting tarballs into
`filen-desktop` before packaging.

## Download

```sh
curl -LO https://github.com/ark3us/filen-plus/releases/latest/download/Filen_linux_x86_64.AppImage
chmod +x Filen_linux_x86_64.AppImage
```

The filename carries no version, so that URL never changes. The release notes name the three commits the
artifact was built from, and a `.sha256.txt` sits next to it.

## Building locally

Clone the three repos as siblings of these scripts, then:

```sh
./build-appimage.sh                  # -> filen-desktop/prod/Filen_linux_<arch>.AppImage
./install-desktop.sh                 # register it in the application menu
```

Needs Node >= 20 for the build itself, but npm >= 12 for `npm ci --allow-git` (two dependencies are git
specs). `ARCH=arm64` cross-builds; `FORCE_INSTALL=1` reinstalls every repo's dependencies.

## Releasing

Push a tag here and that tag is the version:

```sh
git tag v3.0.53-plus.1
git push origin v3.0.53-plus.1
```

`.github/workflows/build.yml` checks the three repos out side by side, sets `filen-desktop`'s version to
the tag (minus a leading `v`) so the app reports it, runs `build-appimage.sh` — the exact script above, so
CI cannot drift from a local build — and publishes the AppImage on a release named after the tag. A tag
that is not valid semver fails in the first seconds rather than after the build.

The tag pins only this repo: the three sources are always built from their `develop` tips, and the release
notes record which commits those were. The Actions tab also has a manual run with per-repo branch inputs
for trying a triple out; it uploads an artifact and publishes nothing.

If any of the three forks is private, `GITHUB_TOKEN` cannot read it — add a fine-grained PAT with
**Contents: read** on them as the `SOURCE_REPOS_TOKEN` secret here. Public forks need nothing.
