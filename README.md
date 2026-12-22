# Calendar Alarm for iOS

Native SwiftUI/EventKit app with calendar selection, multiple lead times, per-calendar preferences, skip/undo, snooze/dismiss, and system/light/dark appearance. Calendar access is read-only; meeting data stays on the device.

**Alarms currently require the app to remain in the foreground.** Leaving the foreground stops timers and audio. Background, lock-screen, and terminated-process delivery are unavailable. Every real delivery rechecks the occurrence and settings before sound.

<p>
<!-- Replace with https://apps.apple.com/app/id<numeric-id> once the App Store listing exists. -->
<a href="https://cal-alarm.ellenox.com/"><img src="docs/badges/app-store.svg" alt="Download on the App Store" height="48"></a>
</p>

The App Store listing is coming soon.

## Setup

Requires macOS, Xcode 26+, and Python 3.10+. CI pins Xcode 26.3; the deployment target is iOS 17. Open CalendarAlarm.xcodeproj and select the CalendarAlarm scheme.

Run commands from this project directory:

```sh
./scripts/check.sh
```

The full gate validates privacy configuration, runs Python regressions and native XCTest rules/application/settings tests, then builds an unsigned simulator app. Set IOS_SIMULATOR_ID to choose an installed iPhone simulator.

## Build and test separately

```sh
./scripts/test.sh
./scripts/build.sh simulator
```

Simulator output is build/CalendarAlarm-simulator.zip. For a device archive, configure developer-owned signing/provisioning in Xcode, then run:

```sh
DEVELOPMENT_TEAM=YOUR_TEAM_ID ./scripts/build.sh archive
```

The archive is build/CalendarAlarm.xcarchive. Use a physical device to verify EventKit, audio, and lifecycle behavior.

On Linux, only privacy/Python checks are available:

```sh
./scripts/check-source.sh
```

These checks do not compile Swift or run XCTest. Native Apple/device verification remains a release requirement.

## Documentation

- [Contributing](CONTRIBUTING.md), [agent instructions](AGENTS.md), and [security](SECURITY.md).
- [MIT License](LICENSE) and [Source Sans 3 font license](CalendarAlarm/Resources/SourceSans3-OFL.txt).

## Restrictions

- **Sound requires iOS 26+ and alarm permission.** AlarmKit uses the sound selected in Settings (Device default, Bell, or Chime) in the foreground, background, and on the lock screen. iOS 17–18 shows calendar alerts silently.
- The app requests background refresh no earlier than 15 minutes later; iOS may take longer. New events are added on the next refresh, so even events 30 minutes away may be missed. Open the app to refresh immediately.
- Background refresh may become more frequent as iOS learns your usage patterns. Regular use can help, but iOS controls timing and may delay or skip refresh.

This repository builds independently using Swift and Xcode. Its own CI runs .github/workflows/check.yml. Source is licensed under the [MIT License](LICENSE). Signing and store preparation remain release requirements.

<sub>Apple and the Apple logo are trademarks of Apple Inc., registered in the U.S. and other countries. App Store is a service mark of Apple Inc., registered in the U.S. and other countries.</sub>
