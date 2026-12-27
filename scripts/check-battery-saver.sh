#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
CHECK_DIR=$(mktemp -d)
trap 'rm -rf "$CHECK_DIR"' EXIT
# Link the production controller against a fake hardware reader, not the screen.
sed '/^import WattwindCore$/d' Sources/WattwindApp/BatterySaverController.swift > "$CHECK_DIR/Controller.swift"
swiftc -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk Sources/WattwindCore/BrightnessSaverPolicy.swift "$CHECK_DIR/Controller.swift" Tests/StandaloneBatterySaver/main.swift -o "$CHECK_DIR/check"
"$CHECK_DIR/check"
