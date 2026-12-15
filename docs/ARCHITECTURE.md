# Architecture

CacheSluice is a single Windows x64 executable with an embedded PowerShell 5.1 engine.

```
CacheSluice.exe (C# host, .NET Framework 4.8, x64)
├─ embedded CacheSluiceMenu.ps1  (PathGuard + Handlers + Engine + menu)
├─ embedded config/rules.json
├─ embedded config/guidance.json
└─ temporary working directory (extracted on start, removed on exit)
```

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
| `lib/PathGuard.ps1` | Path normalization, C: boundary, protected roots/known folders/workspaces, reparse-point protection, running-process detection, admin/pending-reboot detection |
| `lib/Handlers.ps1` | Rule target handlers: `contents`, `aged-files`, `temp`, `chromium`, `firefox`, `profile-caches`, `named-dirs`, `old-versions`, `steam-shadercache`, `uwp-tempstate`; per-file delete/skip/manifest accounting; recycle-bin statistics |
| `lib/Engine.ps1` | Rule/guidance loading, selection (Standard/Deep, include/exclude), totals/status, apply orchestration, reports/logs/manifest, Audit mode, CLI main |
| `build/menu.ps1` | Keyboard-only menu; calls the engine in-process and prints summaries |
| `CacheSluice.ps1` | Script-mode CLI for advanced use (preview/apply/audit/json/manifest/include/exclude) |

## Rule model

Rules are JSON objects with `id`, `name`, `tier` (`S` standard or `D` deep), optional `sensitive: true`, `processes`, `admin`, and one or more targets. Target `kind` selects the handler; `minAgeDays`/`deepMinAgeDays` and per-target `processes` override the rule defaults. Paths use `%LOCALAPPDATA%`, `%APPDATA%`, `%PROGRAMDATA%`, `%PROGRAMFILES%`, `%PROGRAMFILES(X86)%`, `%SYSTEMDRIVE%`, `%WINDIR%`, `%USERPROFILE%` tokens.

`config/guidance.json` holds read-only guidance items (R/X). They are never executed automatically.

## Safety invariants

- Only `C:` drive targets; no user-directory-root or recursive root scans.
- Protected paths are excluded before enumeration/removal; reparse points are never followed.
- Relevant running applications cause a rule/target to be skipped; locked files are skipped, never force-unlocked.
- Sensitive rules (`sensitive: true`, D only) are excluded from `-Yes` unattended runs unless explicitly included; the menu's choice `3` is the explicit deep-clean selection.
- No process termination, no auto-elevation, no registry/service/task writes, no external cleaner binaries.
- Reports do not include computer name or user name.

## Reports and logs

Script mode writes `reports/cachesluice-<timestamp>.json` and `logs/cachesluice-<timestamp>.log`; `-Manifest` adds a per-file CSV. The single-file executable uses its temporary working directory, which is deleted on exit. `-Audit` is read-only and classifies large directories for information only.

## Known limitations

- Only the C: drive is processed; other drives and multi-user profiles are out of scope.
- Administrator rules are skipped unless the process is elevated.
- A running application's cache is skipped rather than partially cleaned.
- Some application cache layouts change between versions; rules target documented/stable cache directories and skip missing paths.
- No GUI, installer, updater, telemetry, or background service.
