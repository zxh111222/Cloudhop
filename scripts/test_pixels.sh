#!/bin/sh
# Native and portable code paths under AddressSanitizer + UBSan.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pixels=app/Sources/SkyPixels
for kind in native portable; do
    set --
    if [ "$kind" = portable ]; then set -- -U__ARM_NEON; fi
    "${CC:-clang}" -std=c11 -Wall -Wextra -Werror -O1 -g -fno-omit-frame-pointer \
        -fsanitize=address,undefined -fno-sanitize-recover=all -I "$pixels/include" "$@" \
        "$pixels/SkyPixels.c" scripts/pixels_sanitize.c -o "$work/$kind"
    printf '%s: ' "$kind"
    "$work/$kind"
done
