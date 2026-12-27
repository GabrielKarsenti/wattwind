#!/bin/bash
# Checks how activity history is read. With a database and a day, prints that day's overloads instead.
set -euo pipefail
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
swiftc -O -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -I Sources/CSQLite Sources/WattwindCore/Database.swift Sources/WattwindCore/ActivityHistory.swift Sources/WattwindCore/FanHistory.swift Tests/StandaloneActivity/main.swift -o "$check_dir/check"
"$check_dir/check" "$@"
