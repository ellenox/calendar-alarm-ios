#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$(uname -s)" != Darwin ]; then
    echo 'iOS application tests require macOS with Xcode 26+ and an installed iOS simulator runtime.' >&2
    exit 1
fi
if [ -z "${IOS_SIMULATOR_ID:-}" ]; then
    sdk_version=$(xcrun --sdk iphonesimulator --show-sdk-version)
    devices_json=$(mktemp)
    trap 'rm -f "$devices_json"' EXIT HUP INT TERM
    xcrun simctl list devices available --json > "$devices_json"
    IOS_SIMULATOR_ID=$(python3 - "$devices_json" "$sdk_version" <<'PY'
import json
import sys
with open(sys.argv[1]) as source:
    devices = json.load(source)['devices']
runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-' + sys.argv[2].replace('.', '-')
phones = [d for d in devices.get(runtime, []) if d.get('isAvailable') and d['name'].startswith('iPhone')]
if not phones:
    raise SystemExit('Install an iPhone simulator for the selected Xcode iOS SDK, or set IOS_SIMULATOR_ID.')
print(phones[0]['udid'])
PY
    )
fi
mkdir -p "$project_root/build"
xcodebuild -project "$project_root/CalendarAlarm.xcodeproj" \
    -scheme CalendarAlarm -configuration Debug \
    -destination "platform=iOS Simulator,id=$IOS_SIMULATOR_ID" \
    -derivedDataPath "$project_root/build/DerivedData" \
    CODE_SIGNING_ALLOWED=NO test
