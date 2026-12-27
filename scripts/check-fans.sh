#!/bin/bash
# Checks the fan rules with pretend fans, so it never touches the real ones.
set -euo pipefail
cd "$(dirname "$0")/.."
CHECK_DIR=$(mktemp -d)
trap 'rm -rf "$CHECK_DIR"' EXIT
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
# MacFanHardware needs the C reader; everything else is plain Swift.
sed "/^\/\/\/ Each user keeps it on one queue/,\$d" Sources/FanKit/FanHardware.swift > "$CHECK_DIR/FanHardware.swift"
swiftc -sdk "$SDK" "$CHECK_DIR/FanHardware.swift" Sources/FanKit/Fan{Sensors,Policy,Wire}.swift Tests/StandaloneFans/*.swift -o "$CHECK_DIR/check"
"$CHECK_DIR/check"
