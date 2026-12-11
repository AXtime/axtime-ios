#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Generates the Xcode project and runs the unit tests on an available iPhone simulator.
# Usage: scripts/test.sh [extra xcodebuild arguments]
set -eu
cd "$(dirname "$0")/.."
xcodegen generate --quiet
SIM="${AXTIME_SIMULATOR:-$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = [d for runtime, ds in json.load(sys.stdin)["devices"].items() if "iOS" in runtime for d in ds]
print(next(d["name"] for d in reversed(devices) if d["name"].startswith("iPhone")))
')}"
echo "Testing on $SIM"
xcodebuild test -project AXtime.xcodeproj -scheme AXtime \
  -destination "platform=iOS Simulator,name=$SIM" \
  -only-testing:AXtimeTests "$@"
