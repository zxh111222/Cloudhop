#!/bin/sh
# Run at any path to regenerate the ICNS and README preview from CloudArt.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
temp=$(mktemp -d)
trap 'rm -f "$temp/render"; rmdir "$temp"' EXIT
swiftc "$root/app/Sources/SkydiveClient/UI/CloudArt.swift" "$root/app/scripts/make_icon.swift" -o "$temp/render"
CLOUDHOP_ICON_ART="$root/app/Resources/CloudhopWing.png" SKYDIVE_ICON_PREVIEW="${SKYDIVE_ICON_PREVIEW:-$root/docs/images/icon.png}" "$temp/render" "${1:-$root/app/Resources/AppIcon.icns}"
