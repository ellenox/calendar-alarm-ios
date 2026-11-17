# AGENTS.md

Standalone iOS project instructions. This folder owns its Xcode project, sources, assets, scripts, tests, CI, and contributor/release documents. No parent or sibling checkout is required.

Read this first. See [CONTRIBUTING.md](CONTRIBUTING.md) for the contribution workflow.

---

## Product invariants

This is a local-first, read-only iOS calendar alarm utility.

Unless an approved product change says otherwise:

- no account or OAuth,
- no backend or cloud sync,
- no analytics/advertising SDK or network client,
- no calendar editing or upload,
- no AI meeting classifier or hidden content heuristics,
- no background-audio keepalive or unrelated background mode,
- no background/system alarm delivery without demonstrated pre-sound validation or explicit product approval.

EventKit is the calendar source of truth.

Calendar Alarm owns its alarm lead time.

Foreground audio re-checks current calendar state before ringing. Authorized iOS 26+ system delivery can ring on a previously scheduled alarm if the app has not yet observed a calendar change.

App-owned timers/audio remain foreground-only and stop on inactivity/background. Authorized iOS 26+ AlarmKit schedules remain active. Keep OS/authorization limits and the approved stale-alarm exception visible in setup, status, settings, details, ringing, and release copy.

---

## Working process

Before coding:

1. understand the current flow end-to-end,
2. inspect nearby code/tests,
3. read only relevant docs,
4. identify the smallest correct change,
5. write/update behaviour tests,
6. implement,
7. run relevant checks,
8. inspect the diff.

Do not mix unrelated refactors into feature work.

Do not create speculative architecture or TODO frameworks.

Preserve established conventions unless the task intentionally changes them.

For new UI-heavy work, prefer:

```text
UI with fixtures
→ contracts/domain behaviour
→ platform implementation
→ integration/regression tests
```

---

## Coding style

Choose:

```text
simple
→ explicit
→ testable
→ reversible
```

- small functions,
- one clear job per function,
- early returns when clearer,
- intent-revealing names,
- immutable domain values,
- explicit state transitions,
- no hidden global mutable state.

Prefer plain functions for domain behaviour.

Use structs/enums for values and meaningful states. Use classes/actors when observable state, isolation, or framework integration requires them.

Do not create classes merely to group functions.

Avoid generic `Manager`, `Helper`, `Utils`, `Common`, or `Base` abstractions.

Comments explain **why**, a platform constraint, or a non-obvious product rule.

### Swift strictness

- keep compiler warnings clean; preserve warnings-as-errors,
- prefer explicit optional handling,
- avoid force unwraps, `try!`, and `as!`,
- keep observable UI state on the main actor,
- pass immutable Sendable values across the EventKit actor boundary,
- respect cancellation and generation/session checks after asynchronous work,
- do not hide isolation problems with unsafe annotations or suppress warnings merely to make CI green,
- model meaningful states explicitly rather than with unrelated booleans/optionals.

A suppression, unsafe assertion, or unchecked concurrency annotation needs a concrete boundary reason.

---

## Architecture boundaries

```text
SwiftUI views
 ↓
main-actor application state/use cases
 ↓
pure Swift rules
 ↑
EventKit, settings, and audio adapters
```

Rules:

- rules must not depend on SwiftUI, EventKit, AVFoundation, or device I/O,
- views must not query EventKit, access UserDefaults, or control audio directly,
- lifecycle and framework callbacks stay thin,
- mutable EKEvent/EKCalendar objects never escape the calendar adapter,
- provider queries run off the UI actor,
- inject calendar/settings/audio boundaries and clock/sleep functions,
- use native SwiftUI controls and safe areas while matching the reference's tokens and flows,
- keep fixture readers/stores silent and separate from real device adapters.

Do not collapse boundaries for convenience. Do not invent layers with no responsibility.

Use existing explicit wiring; no dependency-injection framework without a demonstrated wiring problem and architecture change.

---

## Calendar + alarm rules

Use EventKit only.

- query selected calendars and concrete occurrences within the documented horizon,
- do not implement recurrence logic; let EventKit expand recurrence,
- run provider queries off the UI actor,
- read only fields the feature needs,
- keep classification and timing deterministic and pure in `AlarmRules.swift`,
- do not add hidden title/description/organizer heuristics or a separate policy library.

For alarms:

- preserve opaque event/calendar IDs, occurrence start, and lead checkpoint,
- preserve existing UTF-16 length-prefixed identities and Codable storage fields,
- make reconciliation idempotent and stale triggers harmless,
- re-query/re-classify immediately before app-owned sound, including snoozes; system delivery follows the approved contract,
- re-check current settings after provider I/O,
- reject old validation results after inactivity/background/resume,
- consume each checkpoint once; keep distinct checkpoints independent,
- silence immediately on dismiss/snooze and reject stale delivery actions,
- activate audio only while a foreground delivery is ringing.

Do not enable AlarmKit/local-notification delivery until pre-sound validation is demonstrated or an explicit product decision approves a different iOS guarantee. Do not claim background, lock-screen, or terminated-process delivery.

---

## Permissions + privacy

Least privilege is an invariant.

Any new usage-description key, entitlement, background mode, or privacy declaration requires:

1. a real product requirement,
2. architecture/doc update,
3. automated privacy-check update,
4. user explanation where appropriate.

Explain read-only use before requesting EventKit read-capable Full Access. Write-only authorization is an explicit unsupported reader state. Do not add calendar writes, network clients, or background modes for convenience.

Do not persist or production-log meeting content merely for convenience, including:

- title,
- description,
- attendees,
- location,
- conferencing URL.

Prefer operational counts/status codes.

Store settings and minimal operational identifiers, not a duplicate calendar database. Preserve the UserDefaults declaration in `PrivacyInfo.xcprivacy`.

---

## Dependencies

Every dependency has maintenance and privacy cost.

Before adding one ask:

1. do Swift/Foundation or native Apple frameworks already provide this?
2. can it be implemented clearly in a small amount of code?
3. does the dependency materially simplify the system?
4. is it maintained?
5. does it add permissions, network access, startup work, background execution, or data collection?

Do not add competing libraries for the same concern.

No CocoaPods, shared Kotlin framework, or project generator without a demonstrated requirement and architecture change.

No relational store while settings and minimal operational state are sufficient.

---

## Errors

Expected platform outcomes are explicit application states.

Examples:

- calendar permission denied/restricted/write-only,
- provider unavailable,
- invalid or unreadable settings,
- persistence failure,
- playback failure.

Catch errors only to recover, add useful context, clean up, or translate them into a stable result.

Never silently swallow provider/storage/playback failure. Handle cancellation explicitly and clean up without converting it into a spurious platform failure.

Do not use raw exception strings as application contracts or log calendar content. Preserve the documented operational limits of EventKit queries.

---

## Tests

Tests are part of implementation.

For core behaviour:

```text
failing test
→ smallest implementation
→ passing test
→ refactor
```

Prioritize tests for:

- classification and provider-to-domain mapping,
- trigger-time calculation and scheduling boundaries,
- stable opaque identities and recurrence,
- reconciliation idempotency and independent checkpoints,
- moved/cancelled/declined/deleted events and changed selections/offsets,
- stale/duplicate/early delivery,
- skip/undo, snooze/dismiss, stale actions, and persistence failures,
- permission revocation, cancellation, and background/resume races,
- disabled-calendar edits, inherited/custom times, and settings validation,
- privacy/usage-description/storage invariants.

Test behaviour, not private implementation trivia.

Every meaningful production bug gets a regression test unless explicitly waived.

Use injected clocks/readers/stores/audio for deterministic tests and real Apple/device tests where mocks would hide the behaviour being verified. Keep previews/tests invented and silent unless deliberately running authorized device audio checks.

---

## Repository checks

`./scripts/check.sh` is the canonical local/CI health gate on macOS.

It includes:

- privacy configuration checks,
- Python privacy regressions,
- native XCTest rules/application/settings tests,
- unsigned simulator build,
- compiler warnings-as-errors.

Use Xcode 26+ and Python 3.10+; CI pins Xcode 26.3. `./scripts/test.sh` runs native XCTest; IOS_SIMULATOR_ID selects an installed simulator.

On Linux, `./scripts/check-source.sh` runs privacy/Python checks only. The full gate must fail on unsupported hosts rather than silently skip native work.

Use narrow tests while iterating; run the broader gate before completion when practical.

Never claim an unrun check passed.

Before finishing:

1. inspect the diff,
2. remove debug code,
3. verify no secrets/calendar content entered fixtures or logs,
4. verify no unexpected usage descriptions, entitlements, background modes, or privacy changes appeared,
5. run relevant checks.

Report files changed, commands/results, skipped checks, and known device/platform limitations.

---

## Decision rule

When uncertain:

```text
smaller change
→ explicit behaviour
→ native platform capability
→ deterministic logic
→ easy test
→ easy rollback
```

Build the smallest correct version of the product described above.

## Area checks and release

Keep Xcode configuration, scripts, assets, tests, CI, and required documents local. Preserve user-script sandboxing and the checked-in project/scheme. Keep affected native and reference tests consistent when behaviour changes.

Follow `CONTRIBUTING.md`. Real EventKit authorization/mapping, foreground audio/routing, lifecycle, accessibility, and safe areas require Apple/device evidence. Simulator builds and mocked tests do not establish device reliability or App Store readiness.

Device archives require developer-owned signing. Never commit a fixed team ID, certificates, profiles, keys, or publisher credentials. A simulator zip is not an IPA.
