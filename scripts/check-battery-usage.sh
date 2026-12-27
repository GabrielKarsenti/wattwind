#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
swiftc -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk Sources/WattwindCore/BatteryUsage.swift Tests/StandaloneBatteryUsage/main.swift -o "$check_dir/check"
"$check_dir/check"
