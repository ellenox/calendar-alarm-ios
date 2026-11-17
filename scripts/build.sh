#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
if [ "$(uname -s)" != Darwin ]; then
    echo 'iOS builds require macOS with Xcode 26+.' >&2
    exit 1
fi
command -v xcodebuild >/dev/null 2>&1 || { echo 'xcodebuild is required.' >&2; exit 1; }
mode=${1:-simulator}
output_dir="$project_root/build"
mkdir -p "$output_dir"

case "$mode" in
    simulator)
        xcodebuild -project "$project_root/CalendarAlarm.xcodeproj" \
            -scheme CalendarAlarm -configuration Debug -sdk iphonesimulator \
            -destination 'generic/platform=iOS Simulator' \
            -derivedDataPath "$output_dir/DerivedData" \
            "ARCHS=$(uname -m)" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build
        app_path="$output_dir/DerivedData/Build/Products/Debug-iphonesimulator/CalendarAlarm.app"
        python3 "$project_root/scripts/verify-privacy.py" "$app_path"
        ditto -c -k --sequesterRsrc --keepParent "$app_path" "$output_dir/CalendarAlarm-simulator.zip"
        echo "Simulator app: $output_dir/CalendarAlarm-simulator.zip"
        ;;
    archive)
        : "${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to your Apple development team ID.}"
        xcodebuild -project "$project_root/CalendarAlarm.xcodeproj" \
            -scheme CalendarAlarm -configuration Release -destination 'generic/platform=iOS' \
            -archivePath "$output_dir/CalendarAlarm.xcarchive" \
            "DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM" archive
        python3 "$project_root/scripts/verify-privacy.py" \
            "$output_dir/CalendarAlarm.xcarchive/Products/Applications/CalendarAlarm.app"
        echo "Device archive: $output_dir/CalendarAlarm.xcarchive"
        ;;
    *)
        echo 'Usage: scripts/build.sh [simulator|archive]' >&2
        exit 1
        ;;
esac
