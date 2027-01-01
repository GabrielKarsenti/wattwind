#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
CHECK_DIR=$(mktemp -d)
trap 'rm -rf "$CHECK_DIR"' EXIT
# The production controller with pretend displays, not the screen.
sed '/^import WattwindCore$/d' Sources/WattwindApp/ExtraBrightnessController.swift > "$CHECK_DIR/Controller.swift"
swiftc -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk Sources/WattwindCore/ExtraBrightness.swift "$CHECK_DIR/Controller.swift" Tests/StandaloneExtraBrightness/main.swift -framework SwiftUI -o "$CHECK_DIR/check"
"$CHECK_DIR/check"
