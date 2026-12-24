#!/bin/bash
# Optional Mac check. Does not request permissions, operate the user's pointer
# or query any app except a test process created by the test itself.
set -eu
cd "$(dirname "$0")/.."
tmp="$(mktemp -d -t cloudhop-aim)"
trap 'rm -rf "$tmp"' EXIT
swiftc scripts/fixtures/AdjacentButtons.swift -o "$tmp/CloudhopAimFixture"
CLOUDHOP_AIM_FIXTURE="$tmp/CloudhopAimFixture" app/scripts/test.sh --filter "AimIntegrationTests"
