#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
CHECK_DIR=$(mktemp -d)
trap 'rm -rf "$CHECK_DIR"' EXIT
swiftc -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -I Sources/CSQLite Sources/WattwindCore/Database.swift Sources/WattwindCore/BrightnessSaverPolicy.swift Tests/StandaloneEfficiency/main.swift -o "$CHECK_DIR/check"
"$CHECK_DIR/check"
