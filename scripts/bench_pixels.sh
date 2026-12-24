#!/bin/sh
# Compare exactly the two frame gates on synthetic BGRA. No desktop access.
set -eu
cd "$(dirname "$0")/.."
ref=${1:-.work/reference}
source="$ref/app/Sources/FreefallClient/FrameGate.swift"
[ -f "$source" ] || { echo "Provide the Freefall checkout as argument 1" >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pixels=app/Sources/SkyPixels
sed 's/FrameGate/UpstreamFrameGate/g' "$source" > "$work/Upstream.swift"
printf 'module SkyPixels { header "%s/%s/include/SkyPixels.h" export * }\n' "$PWD" "$pixels" > "$work/module.modulemap"
clang -Wall -Werror -O3 -I "$pixels/include" -c "$pixels/SkyPixels.c" -o "$work/gate.o"
cp scripts/bench_pixels.swift "$work/main.swift"
swiftc -O -whole-module-optimization -I "$work" "$work/Upstream.swift" app/Sources/SkydiveClient/FrameGate.swift "$work/main.swift" "$work/gate.o" -o "$work/compare"
"$work/compare"
