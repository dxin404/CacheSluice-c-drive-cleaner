# Changelog

## 1.3.0 — 2026-12-22

First update after the 1.2.0 Microsoft Store release; both the legacy ClearC product and CacheSluice remain published in the Microsoft Store.

- **Rules and safety**: schema v2 app rules expanded to **49 app families / 165 rules**; global protections for Steam `common`/`workshop`/`userdata`/`downloading`/`temp`; game-category grouping; multi-drive support for local fixed NTFS drives with per-drive protected roots; Steam library discovery via registry and `libraryfolders.vdf` (`%STEAMLIBRARIES%`, `%FIXEDDRIVES%`).
- **Offline cache classifier**: lightweight 14-feature logistic model (advisory only) with AI hint/reason fields in the GUI; never changes tier/deletable.
- **Experimental (Beta) features — default off**: in-process NTFS transparent compression/decompression (`FSCTL_SET_COMPRESSION`, dry-run by default, rollback, journal/undo, no external processes) and a KB-level depthwise CNN content classifier (6,774 parameters, 35,398-byte int8 model, pure C# inference). Both require explicit opt-in and risk confirmation; content analysis is advisory/veto only. Synthetic holdout: content accuracy 96.05%, safety accuracy 95.37% (known LevelDB Local Storage confusion); not a real-world precision claim.
- **Fixes**: relative-path `never` entries (e.g. `User\settings.json`) are now preserved during app-rule cleanup; all PowerShell scripts carry UTF-8 BOM for en-US Windows PowerShell 5.1; CLI `-Json` is ASCII-safe (`\uXXXX`) for legacy console code pages.
- **Verification**: host tests 401 + 37 + 53 + 49 checks; Windows 11 Enterprise Eval en-US VM run: 33 checks PASS, 0 FAIL, 0 UNKNOWN (new experimental suites 53/0/0 and 41/0/1 SKIP, GUI Beta card default-off/risk check PASS).
- Store update 2 (package 1.3.0.0) was submitted for certification on 2026-12-22 (currently 正在认证更新; Store still serves 1.2.0 until certification passes) and GitHub release v1.3.0 uses the rebuilt GUI/CLI/MSIX; Windows builds remain unsigned on GitHub (Store re-signs its package).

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
