#!/bin/sh
# Cloudhop installs only from an explicitly supplied release. Example:
# SKYDIVE_RELEASE_URL=file:///path/to/release sh docs/install.sh
# A checksum that is missing or does not match stops the script before
# anything is mounted or installed. It never uses sudo.
#
# Optional settings (environment):
#   SKYDIVE_INSTALL_DIR   where Cloudhop.app (macOS) or skydive (Linux) goes
#   SKYDIVE_NO_OPEN=1     do not open the app when done
#   SKYDIVE_RELEASE_URL   fetch release files from here instead (mirrors, tests)
#   SKYDIVE_OS, SKYDIVE_ARCH   override uname (tests)
set -eu

REPO='{{REPO_SLUG}}'
DMG_NAME=Cloudhop-macOS.dmg
APPIMAGE_NAME=Skydive-linux-x86_64.AppImage
MSI_NAME=Skydive-windows-x64.msi
SUMS_NAME=SHA256SUMS

TMP=""
MNT=""
STAGE=""
OLD=""

say() { printf '%s\n' "$*"; }
fail() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [ -n "$MNT" ]; then
    env -u HOME hdiutil detach -quiet "$MNT" >/dev/null 2>&1 || env -u HOME hdiutil detach -force -quiet "$MNT" >/dev/null 2>&1 || true
  fi
  if [ -n "$OLD" ] && [ -d "$OLD" ] && [ ! -e "$DEST/Cloudhop.app" ]; then
    mv "$OLD" "$DEST/Cloudhop.app" || { say "Keep the backup at $OLD"; STAGE=""; }
  fi
  if [ -n "$STAGE" ]; then rm -rf "$STAGE"; fi
  if [ -n "$TMP" ]; then rm -rf "$TMP"; fi
}

release_base() {
  if [ -n "${SKYDIVE_RELEASE_URL:-}" ]; then
    BASE=${SKYDIVE_RELEASE_URL%/}
    return
  fi
  case "$REPO" in
    *'{{'*) fail "unrendered template. Set SKYDIVE_RELEASE_URL to a trusted release directory." ;;
  esac
  BASE="https://github.com/$REPO/releases/latest/download"
}

# fetch <url> <file>: HTTPS only (file:// for a local mirror), redirects HTTPS only.
fetch() {
  curl -fsSL --proto '=https,file' --proto-redir '=https' --retry 2 -o "$2" "$1" \
    || fail "could not download $1 (is there a release with this file yet?)"
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    echo "none"
  fi
}

# verify <file> <name>: the file's SHA-256 must equal the line for <name> in SHA256SUMS.
verify() {
  expected=$(awk -v n="$2" '{ f = $2; sub(/^\*/, "", f); if (f == n) { print tolower($1); exit } }' "$TMP/$SUMS_NAME")
  [ -n "$expected" ] || fail "$2 is not listed in $SUMS_NAME; nothing was installed"
  case "$expected" in
    *[!0-9a-f]*) fail "$SUMS_NAME has a malformed line for $2; nothing was installed" ;;
  esac
  [ "${#expected}" -eq 64 ] || fail "$SUMS_NAME has a malformed line for $2; nothing was installed"
  actual=$(sha256_of "$1")
  [ "$actual" != "none" ] || fail "need sha256sum or shasum to check the download; nothing was installed"
  [ "$actual" = "$expected" ] || fail "checksum mismatch for $2 (expected $expected, got $actual); nothing was installed"
  say "Checksum OK ($2)"
}

download_checked() {
  # DiskImages' mount helper can reject long mount points and external
  # volumes. Keep the verified image and mount together in a private folder.
  parent=${TMPDIR:-/tmp}
  if [ "$(uname -s)" = Darwin ]; then
    parent=$(getconf DARWIN_USER_TEMP_DIR || printf /private/tmp)
  fi
  TMP=$(mktemp -d "${parent%/}/sky.XXXXXX")
  say "Downloading $1"
  fetch "$BASE/$SUMS_NAME" "$TMP/$SUMS_NAME"
  fetch "$BASE/$1" "$TMP/$1"
  verify "$TMP/$1" "$1"
}

install_macos() {
  ver=$(sw_vers -productVersion 2>/dev/null || echo 0)
  major=${ver%%.*}
  [ "$major" -ge 14 ] 2>/dev/null || fail "Cloudhop needs macOS 14 or newer (this Mac has $ver)."
  command -v hdiutil >/dev/null 2>&1 || fail "hdiutil not found"

  if [ -n "${SKYDIVE_INSTALL_DIR:-}" ]; then
    DEST=$SKYDIVE_INSTALL_DIR
  elif [ -w /Applications ]; then
    DEST=/Applications
  else
    DEST="$HOME/Applications"
    say "/Applications is not writable for this user, installing to $DEST"
  fi

  download_checked "$DMG_NAME"

  MNT="$TMP/mnt"
  mkdir "$MNT"
  if diskutil image attach --help >/dev/null 2>&1; then
    # The system disk service requires a real user home, even for an isolated install.
    env -u HOME diskutil image attach --nobrowse --readOnly --mountPoint "$MNT" "$TMP/$DMG_NAME" || fail "could not open $DMG_NAME"
  else
    env -u HOME hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$TMP/$DMG_NAME" || fail "could not open $DMG_NAME"
  fi
  [ -d "$MNT/Cloudhop.app" ] || fail "Cloudhop.app is not in $DMG_NAME"

  mkdir -p "$DEST" || fail "cannot create $DEST"
  [ -w "$DEST" ] || fail "cannot write to $DEST"
  STAGE=$(mktemp -d "$DEST/.Skydive-install.XXXXXX") || fail "cannot stage in $DEST"
  ditto "$MNT/Cloudhop.app" "$STAGE/Cloudhop.app" || fail "could not copy Cloudhop.app to $DEST"
  [ -x "$STAGE/Cloudhop.app/Contents/MacOS/Cloudhop" ] || fail "missing executable"
  env -u HOME hdiutil detach -quiet "$MNT" >/dev/null 2>&1 || fail "could not unmount the installer"
  MNT=""

  # Move on one volume, with rollback from the EXIT trap if installation fails.
  if [ -e "$DEST/Cloudhop.app" ]; then
    OLD="$STAGE/previous.app"
    mv "$DEST/Cloudhop.app" "$OLD" || fail "could not back up $DEST/Cloudhop.app"
  fi
  mv "$STAGE/Cloudhop.app" "$DEST/Cloudhop.app" || fail "could not move Cloudhop.app into $DEST"
  OLD=""
  say "Installed $DEST/Cloudhop.app"

  if pgrep -x Cloudhop >/dev/null 2>&1; then
    say "Cloudhop is running: quit it from the menu bar and open it again to use this version."
  fi
  if [ "${SKYDIVE_NO_OPEN:-0}" != 1 ]; then
    open "$DEST/Cloudhop.app" || say "Open it from $DEST."
  fi
}

install_linux() {
  arch=${SKYDIVE_ARCH:-$(uname -m)}
  case "$arch" in
    x86_64 | amd64) ;;
    *) fail "the Linux build is for x86_64; this machine is $arch" ;;
  esac
  DEST=${SKYDIVE_INSTALL_DIR:-"$HOME/.local/bin"}

  download_checked "$APPIMAGE_NAME"

  mkdir -p "$DEST" || fail "cannot create $DEST"
  chmod 755 "$TMP/$APPIMAGE_NAME"
  mv "$TMP/$APPIMAGE_NAME" "$DEST/skydive" || fail "could not write $DEST/skydive"
  say "Installed $DEST/skydive"
  case ":$PATH:" in
    *":$DEST:"*) say "Run: skydive" ;;
    *) say "Run: $DEST/skydive (or add $DEST to your PATH)" ;;
  esac
}

main() {
  trap cleanup EXIT
  trap 'exit 130' INT TERM
  command -v curl >/dev/null 2>&1 || fail "curl not found"
  release_base
  os=${SKYDIVE_OS:-$(uname -s)}
  case "$os" in
    Darwin | darwin) install_macos ;;
    Linux | linux) install_linux ;;
    MINGW* | MSYS* | CYGWIN* | Windows* | windows)
      say "On Windows, download and run the installer:"
      say "  $BASE/$MSI_NAME"
      say "Check it against $BASE/$SUMS_NAME"
      ;;
    *) fail "no Skydive build for $os" ;;
  esac
}

# Everything runs from here, so a download cut short by the network runs nothing.
main "$@"
