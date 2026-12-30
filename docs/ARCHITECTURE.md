# Architecture

CacheSluice ships two Windows x64 executables, each a C# host with an embedded in-process PowerShell 5.1 engine (no external processes):

```
CacheSluice.exe (console host, .NET Framework 4.8, x64)
├─ embedded CacheSluiceMenu.ps1  (PathGuard + Classifier + ContentClassifier + Compression + Handlers + Engine + menu)
├─ embedded config/rules.json
└─ embedded config/guidance.json

CacheSluice.Gui.exe (WinForms host, .NET Framework 4.8, x64)
├─ embedded CacheSluiceGui.ps1   (PathGuard + Classifier + ContentClassifier + Compression + Handlers + Discovery + gui.ps1)
├─ embedded config/app-rules.json, cache-classifier.json, cache-content-cnn.json
└─ in-process NTFS compression helper (NtfsCompression.cs) + KB content-CNN inference (ContentCnn.cs)
```

Both hosts extract embedded files to a temporary working directory (removed on exit) and run the engine in-process.

## Startup

`build/Host.cs`:

1. Creates a temporary working directory (temp, then LOCALAPPDATA, current dir, exe dir fallbacks).
2. Extracts the embedded config files and menu script.
3. Starts an **in-process** Windows PowerShell runspace and runs the menu script with the temp path.
4. Hides the console cursor; accepts only `1`/`2`/`3`/`4` key presses; restores the cursor and deletes the temp directory on exit.

No external process is started. The host does not modify the registry, services, startup entries, or the network.

## Engine layers

| File | Responsibility |
|---|---|
| `lib/PathGuard.ps1` | Path normalization, local-fixed-drive boundary (multi-drive), protected roots/known folders/workspaces, shared global user-data filename policy, reparse-point protection, running-process detection (with per-item fresh refresh), admin/pending-reboot detection |
| `lib/Handlers.ps1` | Rule target handlers: `contents`, `aged-files`, `temp`, `chromium`, `firefox`, `profile-caches`, `named-dirs`, `old-versions`, `steam-shadercache`, `uwp-tempstate`; per-file delete/skip/manifest accounting with never + shared user-data checks; recycle-bin statistics |
| `lib/Engine.ps1` | Rule/guidance loading, selection (Standard/Deep, include/exclude), totals/status, apply orchestration, reports/logs/manifest, Audit mode, CLI main |
| `lib/Discovery.ps1` | GUI candidate discovery from app rules (schema v2, 49 families / 165 rules), bounded generic fallback, confidence tiers, content-veto integration, selection deletion re-validation, generic-key deletion |
| `lib/ContentClassifier.ps1` | Experimental (Beta) opt-in KB content-CNN wrapper (≤4 KB/file, ≤12 files/candidate); advisory/veto only |
| `lib/Compression.ps1` | Experimental (Beta) NTFS transparent compression/decompression/undo, journal, shared user-data/never guards, content-veto + stale-key rejection |
| `build/gui.ps1` + `build/GuiHost.cs` | WinForms GUI host and action dispatcher (`scan`/`delete`/`compress`/`decompress`/`undo`); selection JSON carries `enableContent` so destructive rescans use the same content-analysis setting |
| `build/menu.ps1` | Keyboard-only console menu; calls the engine in-process and prints summaries |
| `CacheSluice.ps1` | Script-mode console CLI for advanced use (preview/apply/audit/json/manifest/include/exclude) |

## Rule model

Rules are JSON objects with `id`, `name`, `tier` (`S` standard or `D` deep), optional `sensitive: true`, `processes`, `admin`, and one or more targets. Target `kind` selects the handler; `minAgeDays`/`deepMinAgeDays` and per-target `processes` override the rule defaults. Paths use `%LOCALAPPDATA%`, `%APPDATA%`, `%PROGRAMDATA%`, `%PROGRAMFILES%`, `%PROGRAMFILES(X86)%`, `%SYSTEMDRIVE%`, `%WINDIR%`, `%USERPROFILE%` tokens.

`config/guidance.json` holds read-only guidance items (R/X). They are never executed automatically.

## Safety invariants

- Only ready **local fixed drives** are processed (never network/removable drives); every drive root, system directory, game-install/workshop/userdata area and protected known folder is excluded; no user-directory-root or full-disk scan.
- Protected paths and rule `never` patterns are excluded before enumeration/removal; a shared global user-data policy (cookies/login data/history/bookmarks/Local State/Preferences/Local Storage/IndexedDB/Session Storage/Saved Games/`*.sav`/`*.docx`/`*.xlsx`/`*.pptx`/`*.pdf`/`*.txt`/`*.kdbx`/`*.pst`/`*.ost`) applies to **both** deletion and compression, including the candidate root segment; reparse points are never followed.
- Relevant running applications cause a rule/target/candidate to be skipped. The process snapshot is refreshed per target/candidate right before destructive work, so an app started during cleanup is still skipped; locked files are skipped, never force-unlocked.
- Dynamic compression (Beta) is off by default. The GUI selection JSON carries `enableContent=true` and delete/compress re-run content analysis with the same setting, but content evidence is advisory-only (v1.3.6): it never vetoes/downgrades `Tier`/`Deletable` or skips candidates (`ContentVeto` always false). Stale content-aware keys without that proof are still rejected; rule/never/PathGuard/running/name filters remain the hard protections. Compression additionally requires a local fixed NTFS volume, skips the shared user-data/never/protected set, rolls back on insufficient gain, and journals for undo.
- Sensitive rules (`sensitive: true`, D only) are excluded from `-Yes` unattended runs unless explicitly included; the menu's choice `3` is the explicit deep-clean selection.
- No process termination, no auto-elevation, no registry/service/task writes, no external cleaner binaries, no network access.
- Test-harness environment overrides (`CACHESLUICE_TEST_*`) are honored only with `CACHESLUICE_TEST_HARNESS=1` and are not a security boundary.

## Reports and logs

Script mode writes `reports/cachesluice-<timestamp>.json` and `logs/cachesluice-<timestamp>.log`; `-Manifest` adds a per-file CSV. The single-file executable uses its temporary working directory, which is deleted on exit. `-Audit` is read-only and classifies large directories for information only. Reports/manifests have no separate host/user fields, but absolute local paths may contain the Windows user name/profile path; review before sharing. The experimental compression journal persists at `%LOCALAPPDATA%\CacheSluice\compression-journal.jsonl`.

## Known limitations

- Multi-drive support covers local fixed drives; network/removable drives and multi-user profiles are out of scope.
- Administrator rules are skipped unless the process is elevated.
- A running application's cache is skipped rather than partially cleaned.
- Some application cache layouts change between versions; rules target documented/stable cache directories and skip missing paths.
- The GUI uses a fixed-pixel layout with a DPI-aware manifest; high-DPI (125%/150%) scaling still needs real-machine verification.
- No installer, updater, telemetry, or background service; online rule updates are not implemented.
