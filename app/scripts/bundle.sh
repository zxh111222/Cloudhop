#!/bin/sh
# Build Cloudhop.app and FixtureApp.app into app/build/.
#
#   scripts/bundle.sh                  release build, ad-hoc signature
#   scripts/bundle.sh --personal       this Mac only, fixed local identity + embedded runtime
#   SKYDIVE_CONFIG=debug scripts/bundle.sh debug build (faster, smaller disk use)
#   SKYDIVE_SIGN_ID="Developer ID Application: Name (TEAMID)" scripts/bundle.sh
#                                      Developer ID signature with hardened runtime
#                                      and a secure timestamp (ready to notarize)
#   SKYDIVE_SIGNING=stable scripts/bundle.sh
#                                      a stable identity, so macOS keeps the app's
#                                      privacy permissions across rebuilds (this Mac
#                                      only). `make app` uses this (public #831).
#                                      Which identity: the local one if this Mac
#                                      already has it (from an earlier build), else
#                                      your Apple Development identity when there is
#                                      exactly one, else a self-signed one that
#                                      local-identity.sh creates in its own keychain.
#                                      SKYDIVE_LOCAL_SIGN=1 is the older name.
#   SKYDIVE_SIGNING=adhoc (the default here, and `make app-adhoc`)
#                                      ad-hoc signature: every rebuild drops the
#                                      permissions. The DMG build (scripts/build_dmg.sh)
#                                      never uses a local identity.
#
# Notarization is a separate, manual step (xcrun notarytool); this script never
# uploads anything.
set -eu
cd "$(dirname "$0")/.."

CONFIG="${SKYDIVE_CONFIG:-release}"
SIGN_ID="${SKYDIVE_SIGN_ID:-}"
OUT="build"
# A secure timestamp needs a certificate Apple's timestamp server accepts; a local one has none.
TIMESTAMP="--timestamp"
SIGN_KC=""
# The user's keychain search list, one path per line, without the quotes
# `security list-keychains` prints around each.
keychains() { security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'; }
# Set the search list to the paths on stdin, each one argument (never eval).
set_keychains() {
  set --
  while IFS= read -r kc; do
    [ -n "$kc" ] && set -- "$@" "$kc"
  done
  security list-keychains -d user -s "$@"
}
# Which stable identity. Reads `security find-identity -v -p codesigning` on
# stdin; $1 is 1 when the local signing keychain already exists. Prints
# "local", or "dev <SHA-1> <name>" for the only Apple Development identity.
# The local one wins when it exists: switching identity would drop the grants
# it already holds once more.
sign_choice() {
  if [ "$1" = 1 ]; then cat >/dev/null; echo local; return; fi
  devs="$(grep -E '^[[:space:]]*[0-9]+\) [0-9A-F]{40} "Apple Development: [^"]+"$' || true)"
  if [ -n "$devs" ] && [ "$(printf '%s\n' "$devs" | wc -l | tr -d ' ')" = 1 ]; then
    printf '%s\n' "$devs" | sed -E 's/^[[:space:]]*[0-9]+\) ([0-9A-F]{40}) "(.*)"$/dev \1 \2/'
  else
    echo local
  fi
}

SIGNING="${SKYDIVE_SIGNING:-adhoc}"
[ "${SKYDIVE_LOCAL_SIGN:-0}" = 1 ] && SIGNING=stable
case "$SIGNING" in
  adhoc|stable) ;;
  *) echo "error: SKYDIVE_SIGNING must be adhoc or stable, not $SIGNING" >&2; exit 2 ;;
esac
# A personal install has the same embedded runtime as the DMG, but retains
# this Mac's signing identity across builds. Never select a developer's key,
# change grants or install the app. Finish the network work before signing.
PERSONAL=""
if [ "$#" -gt 0 ]; then
  [ "$#" = 1 ] && [ "$1" = --personal ] || { echo "usage: bundle.sh [--personal]" >&2; exit 2; }
  [ -z "$SIGN_ID" ] || { echo "error: unset SKYDIVE_SIGN_ID for --personal" >&2; exit 2; }
  [ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || {
    echo "error: --personal requires an Apple silicon Mac" >&2; exit 2;
  }
  ROOT="$(cd .. && pwd -P)"
  HOST_PY="$ROOT/.venv/bin/python"
  [ -x "$HOST_PY" ] || HOST_PY=python3
  "$HOST_PY" -c 'import sys; sys.exit(sys.version_info < (3, 11))' || {
    echo "error: --personal requires Python 3.11+" >&2; exit 2;
  }
  CONFIG=release
  SIGNING=stable
  mkdir -p "$ROOT/build/dmg/cache"
  PERSONAL="$(mktemp -d "$ROOT/build/personal.XXXXXXXX")"
  trap 'rm -rf "$PERSONAL"' EXIT
  "$HOST_PY" "$ROOT/scripts/dmg_brain.py" stage --app "$PERSONAL" --cache "$ROOT/build/dmg/cache"
fi
LOCAL_KC="$HOME/Library/Keychains/skydive-signing.keychain-db"
SIGNED_WITH=""
if [ -n "$SIGN_ID" ]; then
  SIGNED_WITH="the identity in SKYDIVE_SIGN_ID"
elif [ "$SIGNING" = stable ]; then
  have_local=0
  [ -f "$LOCAL_KC" ] && have_local=1
  if [ -n "$PERSONAL" ]; then
    choice=local
  else
    choice="$(security find-identity -v -p codesigning 2>/dev/null | sign_choice "$have_local")"
  fi
  TIMESTAMP="--timestamp=none"  # a local build needs no secure timestamp (and no network)
  case "$choice" in
    dev\ *)
      SIGN_ID="$(printf '%s\n' "$choice" | cut -d' ' -f2)"
      SIGNED_WITH="your Apple Development identity ($(printf '%s\n' "$choice" | cut -d' ' -f3-))"
      ;;
    *)
      # Read before local-identity.sh: creating its keychain adds it to the list.
      OLD_KCS="$(keychains)"
      [ -n "$OLD_KCS" ] || { echo "error: cannot read the keychain search list" >&2; exit 1; }
      trap 'printf "%s\n" "$OLD_KCS" | set_keychains; if [ -n "$PERSONAL" ]; then rm -rf "$PERSONAL"; fi' EXIT
      SIGN_ID="$(scripts/local-identity.sh)"
      SIGN_KC="$LOCAL_KC"
      SIGNED_WITH="the local identity \"Skydive Local Signing\" (its own keychain, $LOCAL_KC)"
      # codesign only finds identities on the user's keychain search list, so add
      # the signing keychain while this script runs; the trap puts the list back.
      printf '%s\n%s\n' "$OLD_KCS" "$SIGN_KC" | set_keychains
      echo "    While it builds, this keychain is added to your keychain search list (security list-keychains);"
      echo "    your list is put back when the build ends."
      ;;
  esac
fi

sign() {
  if [ -n "$SIGN_KC" ]; then codesign --keychain "$SIGN_KC" "$@"; else codesign "$@"; fi
}

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG" --product SkydiveApp
if [ -z "$PERSONAL" ]; then
  swift build -c "$CONFIG" --product FixtureApp
  swift build -c "$CONFIG" --product skydive-client
fi
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

make_app() {
  name="$1"; exe="$2"; plist="$3"; ents="$4"; icon="${5:-}"
  app="$OUT/$name.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$BIN/$exe" "$app/Contents/MacOS/$name"
  cp "$plist" "$app/Contents/Info.plist"
  if [ -n "$icon" ]; then
    cp "$icon" "$app/Contents/Resources/$(basename "$icon")"
  fi
  if [ "$name" = Cloudhop ]; then
    # The benchmark's model picks (best overall, best value, best local per
    # provider), read by the app for its defaults and the Models page.
    cp ../LICENSE ../NOTICE "$app/Contents/Resources/"
    cp ../src/skydive/model_picks.json "$app/Contents/Resources/model_picks.json"
  fi
  printf 'APPL????' > "$app/Contents/PkgInfo"
  if [ "$name" = Cloudhop ] && [ -n "$PERSONAL" ]; then
    [ -n "$SIGN_KC" ] && [ -n "$SIGN_ID" ] || { echo "error: no local identity" >&2; exit 1; }
    strip -S "$app/Contents/MacOS/$name"
    mv "$PERSONAL/Contents/Resources/brain" "$app/Contents/Resources/brain"
    # Sign the nested Python runtime in dependency order. The app itself
    # receives the fixed certificate below, after all resources are in place.
    "$HOST_PY" "$ROOT/scripts/dmg_brain.py" sign --app "$PWD/$app" --work "$PERSONAL"
  fi
  if [ -n "$SIGN_ID" ]; then
    sign --force --options runtime "$TIMESTAMP" --entitlements "$ents" --sign "$SIGN_ID" "$app"
  else
    codesign --force --options runtime --entitlements "$ents" --sign - "$app"
  fi
  codesign --verify --strict "$app"
  if [ "$name" = Cloudhop ] && [ -n "$PERSONAL" ]; then
    codesign --verify --deep --strict "$app"
    codesign --verify -R="identifier \"local.skydive.assistant\" and certificate leaf = H\"$SIGN_ID\"" "$app"
    rule="$(codesign -d -r- "$app" 2>&1)"
    case "$rule" in
      *cdhash*) echo "error: personal build still has a build-specific requirement" >&2; exit 1 ;;
      *local.skydive.assistant*) : ;;
      *) echo "error: unexpected app identifier" >&2; exit 1 ;;
    esac
    "$HOST_PY" "$ROOT/scripts/dmg_brain.py" leaks --app "$PWD/$app"
  fi
  echo "    built $app ($(codesign -dv "$app" 2>&1 | grep -E '^(Identifier|Signature)' | tr '\n' ' '))"
}

mkdir -p "$OUT"
make_app "Cloudhop" SkydiveApp Resources/Cloudhop-Info.plist Resources/Cloudhop.entitlements Resources/AppIcon.icns
if [ -n "$PERSONAL" ]; then
  plutil -lint "$OUT/Cloudhop.app/Contents/Info.plist" >/dev/null
  echo "==> done: $OUT/Cloudhop.app with embedded runtime, signed with $SIGNED_WITH."
  echo "    Reuse this identity on this Mac. Install and grant permissions separately."
  exit 0
fi
make_app "FixtureApp" FixtureApp Resources/FixtureApp-Info.plist Resources/FixtureApp.entitlements
# Headless client next to the apps, same signature.
cp "$BIN/skydive-client" "$OUT/skydive-client"
if [ -n "$SIGN_ID" ]; then
  sign --force --options runtime "$TIMESTAMP" --sign "$SIGN_ID" "$OUT/skydive-client"
else
  codesign --force --options runtime --sign - "$OUT/skydive-client"
fi

plutil -lint "$OUT/Cloudhop.app/Contents/Info.plist" "$OUT/FixtureApp.app/Contents/Info.plist" >/dev/null
echo "==> done: $OUT/Cloudhop.app $OUT/FixtureApp.app $OUT/skydive-client"
if [ -z "$SIGN_ID" ]; then
  echo "    signing: ad hoc. Each rebuild drops macOS permissions (Screen Recording, Accessibility, Microphone)."
  echo "    make app signs with a stable identity so they stay; SKYDIVE_SIGN_ID signs with a Developer ID (docs/app.md)."
elif [ "$SIGNING" = stable ] && [ "$SIGNED_WITH" != "the identity in SKYDIVE_SIGN_ID" ]; then
  echo "    signing: $SIGNED_WITH."
  echo "    Why: macOS ties Screen Recording, Accessibility and Microphone to the signature, so with a stable"
  echo "    one they survive rebuilds. Builds signed this way run only on this Mac."
  echo "    Undo: make app-adhoc (ad-hoc signature, permissions drop on each rebuild)."
  if [ -n "$SIGN_KC" ]; then
    echo "    Remove the local identity: make forget-signing (then allow Cloudhop again after the next build)."
  fi
fi
