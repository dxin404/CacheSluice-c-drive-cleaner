# Changelog

## 1.2.0 — 2026-12-15

Renamed the project and GUI preview from **ClearC** to **CacheSluice** to avoid confusion with an existing ClearC product. The legacy Microsoft Store submission (`ClearC` 1.0.0, Store ID `9NJPMG5780LS`) remains in certification and is not modified.

- CacheSluice GUI preview: cache discovery GUI with 35 app families / 106 rules, bounded generic medium fallback, grouped collapsible list, dark custom scrollbar, DPI-aware resizable window, scan/cleanup progress, running-item recheck, prominent selected/released size, inline cleanup results, dark info pages, rounded checkboxes, and a legal disclaimer in Settings.
- Executables and embedded resources renamed to `CacheSluice.exe` / `CacheSluice.Gui.exe`; repository renamed to `dxin404/CacheSluice-c-drive-cleaner`.
- Store documentation clarifies that the current Store product is legacy `ClearC` 1.0.0; a `CacheSluice` Store reservation/submission has not been started.

## 1.0.0 — 2026-12-15

First public release.

- Single-file Windows x64 executable with in-process PowerShell engine and JSON rules.
- Keyboard-only menu: 1 preview / 2 standard cleanup / 3 deep cleanup (sensitive opt-in) / 4 exit.
- Broad rule coverage for consumer and developer caches: browsers, GPU shader caches, development toolchains, game launchers, communication/media apps, Windows temporary and diagnostic files.
- Protected user data: chat histories, editing drafts, game saves, browser identities, Office/OneNote data, install/repair data, system recovery data.
- Run-aware and lock-aware skipping; no process termination, no automatic elevation, no external cleaner tools, no network.
- Privacy cleanup for open-source publication: no host/user fields in reports; machine-specific rules/docs removed.
- Reproducible GitHub Actions build on Windows runners; PE version resource `CacheSluice` / semantic version.
- SignPath Foundation code-signing application prepared; releases marked unsigned until a signed release is published.
