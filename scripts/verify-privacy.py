#!/usr/bin/env python3
"""Enforce the iOS calendar reader's permission and privacy declarations."""

import plistlib
import sys
from pathlib import Path


def verify_bundle(bundle):
    with (bundle / "Info.plist").open("rb") as source:
        info = plistlib.load(source)
    allowed_usage = {"NSCalendarsFullAccessUsageDescription", "NSAlarmKitUsageDescription"}
    actual_usage = {key for key in info if key.endswith("UsageDescription")}
    if actual_usage != allowed_usage or any(not isinstance(info.get(key), str) or not info[key].strip() for key in allowed_usage):
        raise SystemExit(f"Unexpected or missing calendar usage description in {bundle}")
    if info.get("UIBackgroundModes") != ["fetch"]:
        raise SystemExit(f"Only calendar background fetch is permitted in {bundle}")
    if info.get("BGTaskSchedulerPermittedIdentifiers") != ["dev.calendaralarm.ios.calendar-refresh"]:
        raise SystemExit(f"Unexpected calendar refresh task identifiers in {bundle}")
    unexpected = sorted(key for key in info if key in {"NSAppTransportSecurity"})
    if unexpected:
        raise SystemExit(f"Unexpected iOS permissions/capabilities in {bundle}: {unexpected}")
    with (bundle / "PrivacyInfo.xcprivacy").open("rb") as source:
        privacy = plistlib.load(source)
    expected = {
        "NSPrivacyTracking": False,
        "NSPrivacyTrackingDomains": [],
        "NSPrivacyCollectedDataTypes": [],
        "NSPrivacyAccessedAPITypes": [{
            "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
            "NSPrivacyAccessedAPITypeReasons": ["CA92.1"],
        }],
    }
    if privacy != expected:
        raise SystemExit(f"Unexpected iOS privacy declarations in {bundle}")


def main():
    ios = Path(__file__).resolve().parent.parent
    verify_bundle(ios / "CalendarAlarm")
    entitlements = list(ios.glob("**/*.entitlements"))
    if entitlements:
        raise SystemExit("The iOS app must not add entitlements")
    if len(sys.argv) > 2:
        raise SystemExit("Usage: verify-privacy.py [built-app-path]")
    if len(sys.argv) == 2:
        verify_bundle(Path(sys.argv[1]))
    print("iOS calendar/privacy checks passed")


if __name__ == "__main__":
    main()
