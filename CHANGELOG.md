# Changelog

## 1.0.0 — 2026-12-15

First public release.

- Single-file Windows x64 executable with in-process PowerShell engine and JSON rules.
- Keyboard-only menu: 1 preview / 2 standard cleanup / 3 deep cleanup (sensitive opt-in) / 4 exit.
- Broad rule coverage for consumer and developer caches: browsers, GPU shader caches, development toolchains, game launchers, communication/media apps, Windows temporary and diagnostic files.
- Protected user data: chat histories, editing drafts, game saves, browser identities, Office/OneNote data, install/repair data, system recovery data.
- Run-aware and lock-aware skipping; no process termination, no automatic elevation, no external cleaner tools, no network.
- Privacy cleanup for open-source publication: no host/user fields in reports; machine-specific rules/docs removed.
- Reproducible GitHub Actions build on Windows runners; PE version resource `ClearC` / semantic version.
- SignPath Foundation code-signing application prepared; releases marked unsigned until a signed release is published.
