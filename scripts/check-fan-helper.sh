#!/bin/bash
# Runs the app's controller and the helper together with pretend fans. The helper
# is a temporary job of this user, not root, and it is removed at the end.
set -euo pipefail
cd "$(dirname "$0")/.."
CHECK_DIR=$(cd "$(mktemp -d)" && pwd -P)
LABEL=local.wattwind.fanhelper.check
trap 'launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true; rm -rf "$CHECK_DIR"; rm -f "$HOME/Library/Preferences/wattwind.fan.check.plist"' EXIT
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
mkdir "$CHECK_DIR/app"
for f in FanLink FanHelperInstaller FanController; do
    sed '/^import FanKit$/d' "Sources/WattwindApp/$f.swift" > "$CHECK_DIR/app/$f.swift"
done
sed '/^import CFanHardware$/d' Sources/FanKit/FanHardware.swift > "$CHECK_DIR/app/FanHardware.swift"
RULES="$CHECK_DIR/app/FanHardware.swift Sources/FanKit/FanSensors.swift Sources/FanKit/FanPolicy.swift Sources/FanKit/FanWire.swift"
HEADER=Sources/CFanHardware/include/CFanHardware.h
clang -c -O1 -isysroot "$SDK" -ISources/CFanHardware/include Sources/CFanHardware/smc.c -o "$CHECK_DIR/smc.o"
swiftc -sdk "$SDK" -D PRETEND_FANS -import-objc-header "$HEADER" $RULES Tests/StandaloneFans/PretendFans.swift \
    Sources/WattwindFanHelper/main.swift "$CHECK_DIR/smc.o" -framework IOKit -o "$CHECK_DIR/helper" &
HELPER=$!
swiftc -sdk "$SDK" -import-objc-header "$HEADER" $RULES "$CHECK_DIR"/app/Fan{Link,HelperInstaller,Controller}.swift \
    Tests/StandaloneFanHelper/main.swift "$CHECK_DIR/smc.o" -framework IOKit -framework AppKit -o "$CHECK_DIR/check"
wait $HELPER
cp assets/local.wattwind.fanhelper.plist "$CHECK_DIR/job.plist"
/usr/libexec/PlistBuddy -c "Set :Label $LABEL" -c "Set :ProgramArguments:0 $CHECK_DIR/helper" \
    -c "Set :Sockets:Listener:SockPathName $CHECK_DIR/s.sock" -c "Add :EnvironmentVariables dict" \
    -c "Add :EnvironmentVariables:PRETEND_FANS_LOG string $CHECK_DIR/log" "$CHECK_DIR/job.plist"
launchctl bootstrap "gui/$(id -u)" "$CHECK_DIR/job.plist"
"$CHECK_DIR/check" "$CHECK_DIR"
