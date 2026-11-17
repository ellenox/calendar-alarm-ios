# Contributing to Calendar Alarm for iOS

Read [AGENTS.md](AGENTS.md) before changing behavior.

## Workflow

1. Understand the current flow and nearby tests; choose the smallest change.
2. Add meaningful behavior/regression tests, implement, and run the local checks in [README.md](README.md).
3. Review the diff for unrelated edits, generated files, secrets, and real calendar data.
4. Describe the change, commands/results, screenshots where useful, skipped checks, and remaining platform limits in the pull request.

Preserve the UI/application/domain/platform boundaries and existing operational identities. Keep calendar access read-only and recheck every real occurrence before sound. Persist settings and minimal operational IDs, never meeting content.

Update affected native and reference tests when behavior changes. Use invented fixtures/screenshots and isolated stores. Permission/privacy changes require a product requirement, architecture/user explanation, and updated automated checks. Distinguish unit/fixture checks and test compilation from actual device execution. Keep OS/authorization delivery limits and the accepted stale-system-alarm behavior explicit in UI/copy and record EventKit, audio, and lifecycle evidence.

## Repository boundaries

This project owns its sources, assets, configuration, scripts, tests, CI, and contributor documents. Builds/tests must work without parent or sibling files. When working through the parent workspace, commit and push this project first, then update its parent submodule pin.

## Publication

Follow the [security reporting policy](SECURITY.md). Preserve the [Source Sans 3 font license](CalendarAlarm/Resources/SourceSans3-OFL.txt) and the App Store badge attribution when redistributing those assets. Source is licensed under the [MIT License](LICENSE), and contributions are accepted under the same license. Keep signing material and publisher credentials outside source and untrusted PR workflows; ordinary checks do not upload builds or publish releases.

## Coding agents

AGENTS.md is the shared instruction source. CLAUDE.md imports it for Claude Code; keep project rules in AGENTS.md. Each repository has its own local entry point.

Keep instructions concrete, task-relevant, and consistent. Personal preferences belong in the ignored CLAUDE.local.md or .claude/settings.local.json. In Claude Code, use `/context` to inspect loaded instructions and `/memory` to manage instruction files. See [Claude Code's instruction guide](https://code.claude.com/docs/en/memory#share-one-file-with-other-coding-tools).
