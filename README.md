# ohmydebn-package-build

Prerequisites:
```
sudo apt install rubygems reprepro rclone squashfs-tools brotli jq openssl ffmpeg
sudo gem install fpm
```

`squashfs-tools` is needed by `build-package-ohmydebn-t3code.sh` to unpack AppImages.
`brotli` is needed by `build-package-ohmydebn-grok-build.sh` to unpack the Grok binary.
`ffmpeg` (with its VP9 encoder, libvpx) is needed by `build-package-ohmydebn-themes-omarchy-intros.sh` to re-encode the intro clips.
`build-package-ttfx.sh` builds from source with Debian's newer Rust (`rustc-web`, which replaces the default `rustc`), cross-compiling arm64: `sudo dpkg --add-architecture arm64 && sudo apt update && sudo apt install rustc-web cargo-web libstd-rust-web-dev:arm64 gcc-aarch64-linux-gnu`.
`build-package-herdr-core.sh` and `build-package-herdr-app.sh` build from source the same way, plus Zig for the Ghostty library they vendor (`common.sh` downloads the pinned release and checks it). The app also needs the headers its window, GPU and font libraries build against, for both architectures: `sudo apt install pkg-config clang libclang-dev libxcb1-dev libxkbcommon-dev libxkbcommon-x11-dev libwayland-dev libvulkan-dev libfontconfig-dev libfreetype-dev` and the same `-dev` packages with `:arm64`.
`build-package-ohmydebn-aether.sh` builds from source for both architectures and needs only `gcc`, `pkg-config` and the arm64 setup above. It unpacks Go, Node.js and the GTK and WebKit headers into its temporary folder, since the two architectures' WebKit headers can't be installed side by side.
`build-package-ohmydebn-neovim-plugins.sh` runs on amd64 only and needs `gcc-aarch64-linux-gnu` (the arm64 parsers are cross-compiled; `build-package-ttfx.sh` needs it too) and `unshare` (util-linux) for its offline check.

## Layout

These scripts expect sibling directories next to this repo (normally in `~/git/`):

| Directory | Purpose |
|---|---|
| `ohmydebn-packages-staging/` | Built and downloaded `.deb` files (created automatically) |
| `ohmydebn-packages-candidates/` | Neovim plugin sets built for testing before they're published (created automatically; never uploaded) |
| `ohmydebn-packages-testing/` | reprepro testing repo |
| `ohmydebn-packages/` | reprepro stable repo |
| `ohmydebn/`, `omarchy/`, `gTile-OhMyDebn/`, ... | Package sources |

Paths are set in `common.sh` and derived from this repo's location, so the scripts can be run from any directory.
`STAGING_DIR`, `TESTING_REPO` and `STABLE_REPO` can be overridden from the environment.

The staging directory is not a scratch area: `upload-to-repo-stable.sh` includes every package from it, and some debs there (`mint-*`, `spice-vdagent`) are not produced by a script. It replaces each of those packages in stable as a whole, so it stops, before changing anything, if staging lacks an architecture stable has for a package, as it would after a build that failed partway.

## Workflow

1. Build a package, add it to the testing repo, and publish the testing repo: `~/git/ohmydebn-package-build/build-package-<name>.sh`. To build every package whose build script changed since the last OhMyDebn release (uncommitted edits included) and publish the testing repo once at the end, run `build-changed-packages.sh` instead: `--list` shows what it would build, and `--help` explains the rest. It leaves out `ohmydebn` itself, which is built from the release commit, and any package the testing repo already has at the version its script builds: rebuilding it would publish different bytes under a version apt has already seen, so raise the script's `REVISION` to ship a change to the package. Each build script names that version on its `package_version` line (see `common.sh`), before it downloads or removes anything; a script without one is built as before.
2. Promote everything in the staging directory to stable and publish it: `upload-to-repo-stable.sh`

Set `SKIP_UPLOAD=1` on either step to update the local repo without syncing to R2.
After a `SKIP_UPLOAD=1` build, `upload-to-repo-testing.sh` publishes the testing repo by hand.

The ohmydebn, ohmydebn-themes, ohmydebn-templates and ohmydebn-gtile builds package their checkout's working tree, so they stop if it has changes that aren't committed (ignored files don't count). Commit or remove them first.

Uploads prompt once for the rclone config password. To avoid the prompt, set `RCLONE_PASSWORD_COMMAND` in your shell (it runs a command, such as a password manager's, when rclone needs the password). `RCLONE_CONFIG_PASS` works too, but the scripts take it out of the environment before any build step runs and hand it only to rclone: build steps run third-party code.

## Backups of the repos' reprepro files

Each upload also copies that repo's `conf/` and `db/` (reprepro's configuration and package database, which the public buckets leave out) to the private R2 bucket `ohmydebn-reprepro-backup`, under `stable/` or `testing/` in a folder named for the upload's time (UTC). Without them, a lost repo could only be rebuilt by including every deb again by hand. To restore one, pick a folder with `rclone lsd r2:ohmydebn-reprepro-backup/stable` and copy it back into the repo with reprepro not running: `rclone copy r2:ohmydebn-reprepro-backup/stable/<folder> ~/git/ohmydebn-packages`. The published `dists/` and `pool/` come back from the public bucket the same way.

The repo signing key is never put in R2, this bucket included: anyone with access to the Cloudflare account could then sign packages. Keep its backup offline.

## Omarchy themes

Since Omarchy 4.6 the themes come from three repositories, each at a pinned tag and commit (a tag can be moved after its diff was reviewed). `build-package-ohmydebn-themes-omarchy.sh` packages the themes from the `omarchy/` checkout, which must be at `OMARCHY_THEMES_TAG` in `common.sh`, still `OMARCHY_THEMES_COMMIT`, with nothing under `themes/` changed, and their backgrounds from omacom/omarchy-themes-backgrounds at `OMARCHY_BACKGROUNDS_TAG` and `OMARCHY_BACKGROUNDS_COMMIT`, which it clones. `build-package-ohmydebn-themes-omarchy-intros.sh` clones omacom/omarchy-themes-intros at its own pin (`INTROS_TAG` and `INTROS_COMMIT` there), and ships only the clips whose theme and background the themes package has. Both packages take the Omarchy release's version; a new tag of either asset repository on its own is shipped by raising the package's `REVISION`. To move to new releases: `git -C ~/git/omarchy fetch --tags`, check out the new tag there, review the diffs (see "Updating the Omarchy themes" in ohmydebn's `AGENTS.md`), update the pins, and rebuild both packages.

## Oh My Zsh

`build-package-ohmydebn-ohmyzsh.sh` packages Oh My Zsh from one pinned commit (`OMZ_COMMIT`, with its date in `OMZ_DATE`) into `/usr/share/oh-my-zsh`. Oh My Zsh publishes no releases, so to update it pick a newer commit from its `master` branch, try it, change both values, and rebuild.

## Tests

`tests/test-require-omarchy-checkout.sh` tests the Omarchy checkout check (including a tag moved off its pinned commit), `tests/test-clone-omarchy-assets.sh` the same for the backgrounds and intros repositories' pins, `tests/test-build-changed-packages.sh` tests which packages `build-changed-packages.sh` picks and in what order, and that it leaves out what testing already has, with stand-in build scripts and reprepro, and `tests/test-stage-checkout.sh` the uncommitted-changes check. These four use scratch git repositories and touch nothing else. `tests/test-upload-stable-arches.sh` tests `upload-to-repo-stable.sh`'s architecture check against a scratch repo, with uploading off. `tests/test-wget.sh` tests that a failed download names its URL, and that a release lookup GitHub refuses for its hourly limit says so, with a stand-in wget. `tests/test-reprepro-backup.sh` tests that an upload backs up `conf/` and `db/` to the private bucket and asks the rclone password once, with a stand-in rclone. `tests/test-rclone-pass.sh` tests that an rclone password exported in the shell reaches rclone and the upload script but no build step.
