#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Generates the Xcode project and runs the unit tests on an available iPhone simulator.
# Usage: scripts/test.sh [extra xcodebuild arguments]
# AXTIME_SIMULATOR picks a simulator by its id (UDID) instead.
set -eu
cd "$(dirname "$0")/.."
xcodegen generate --quiet
# The newest iOS runtime that has an iPhone, by id: a name alone can match a device that only
# exists on an older runtime, which xcodebuild then can't find (it looks for the latest OS).
SIM="${AXTIME_SIMULATOR:-$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
def version(runtime):
    return [int(n) for n in re.findall(r"\d+", runtime.rsplit(".", 1)[-1])]
runtimes = json.load(sys.stdin)["devices"]
for runtime in sorted((r for r in runtimes if ".iOS-" in r), key=version, reverse=True):
    phones = [d for d in runtimes[runtime] if d["name"].startswith("iPhone")]
    if phones:
        print(phones[0]["udid"], phones[0]["name"], runtime.rsplit(".", 1)[-1], file=sys.stderr)
        print(phones[0]["udid"])
        break
')}"
echo "Testing on simulator $SIM"
xcodebuild test -project AXtime.xcodeproj -scheme AXtime \
  -destination "platform=iOS Simulator,id=$SIM" \
  -only-testing:AXtimeTests "$@"
