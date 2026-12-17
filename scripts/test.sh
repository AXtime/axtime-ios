#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Generates the Xcode project and runs the unit tests on an available iPhone simulator, and on an
# iPhone Duo simulator too when this Xcode has one (Xcode 27.1 or later).
# Usage: scripts/test.sh [extra xcodebuild arguments]
# AXTIME_SIMULATOR picks one simulator by its id (UDID) instead. AXTIME_REQUIRE_DUO=1 (CI) fails
# when there is no iPhone Duo simulator rather than testing on the iPhone alone.
set -eu
cd "$(dirname "$0")/.."
xcodegen generate --quiet
# The newest iOS runtime that has an iPhone, by id: a name alone can match a device that only
# exists on an older runtime, which xcodebuild then can't find (it looks for the latest OS).
# The foldable iPhone Duo is picked on its own, so both shapes of phone run the tests.
SIMS="${AXTIME_SIMULATOR:-$(xcrun simctl list devices available -j | python3 -c '
import json, os, re, sys
def version(runtime):
    return [int(n) for n in re.findall(r"\d+", runtime.rsplit(".", 1)[-1])]
runtimes = json.load(sys.stdin)["devices"]
newest_first = sorted((r for r in runtimes if ".iOS-" in r), key=version, reverse=True)
def pick(wanted):
    for runtime in newest_first:
        phones = [d for d in runtimes[runtime] if wanted(d["name"])]
        if phones:
            print(phones[0]["udid"], phones[0]["name"], runtime.rsplit(".", 1)[-1], file=sys.stderr)
            return phones[0]["udid"]
    return None
phone = pick(lambda name: name.startswith("iPhone") and "Duo" not in name)
# The tests against a real RM server (LiveServerPhotoTests) change the photos of one car, so two
# simulators at once would trip over each other: those runs stay on the one iPhone.
duo = None if os.environ.get("TEST_RUNNER_AXTIME_PHOTO_SERVER") else pick(lambda name: name.startswith("iPhone Duo"))
if duo is None and os.environ.get("AXTIME_REQUIRE_DUO") == "1":
    sys.exit("No iPhone Duo simulator: install Xcode 27.1 or later with its iOS simulator.")
print(" ".join(s for s in (phone, duo) if s))
')}"
# Each simulator becomes a -destination ahead of the extra arguments; xcodebuild tests on all of them.
for SIM in $SIMS; do
  echo "Testing on simulator $SIM"
  set -- -destination "platform=iOS Simulator,id=$SIM" "$@"
done
xcodebuild test -project AXtime.xcodeproj -scheme AXtime -only-testing:AXtimeTests "$@"
