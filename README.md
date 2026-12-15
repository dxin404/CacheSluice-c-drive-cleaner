# CacheSluice

**CacheSluice** is an open-source Windows C: drive cache cleaner with a read-only preview, hard-coded user-data protections, and no telemetry. It ships as a single portable executable and as a Microsoft Store MSIX package: press `1` to preview, `2` for a standard cleanup, `3` for deep cleanup (including opt-in sensitive caches), `4` to exit.

> **Distribution status:** The legacy Microsoft Store submission **`ClearC` 1.0.0** (Store ID `9NJPMG5780LS`, submitted 2026-12-15) is still in certification under the old name; no Store link or approval is claimed. This repository and the portable GUI preview were renamed to **CacheSluice** on 2026-12-15 to avoid conflict with the existing ClearC product. A `CacheSluice` Store product has **not** been reserved or submitted; the existing Store submission is not modified. Unsigned portable releases remain in [Releases](https://github.com/dxin404/CacheSluice/releases) (legacy `v1.0.0` console, old name; `v1.2.0` CacheSluice GUI preview). See [docs/STORE.md](docs/STORE.md) and [CODE_SIGNING.md](CODE_SIGNING.md).

## What it does

CacheSluice removes **regenerable caches** from common Windows applications. It is not a "delete everything large" tool.

- **Standard (2):** main browser caches, shader caches, temporary files, crash dump limits, major application caches (e.g. video editors, chat/meeting WebViews), old logs, package-manager download caches.
- **Deep (3):** additionally includes sensitive caches such as PDF-viewer caches, old application versions, WebView Service Worker caches, updater installers, and other opt-in items. Sensitive items are listed with `*` in the preview.
- **Guidance only:** system protection features (hibernation, page file, WinSxS, Windows.old, restore points, drivers, event logs), Steam download-in-progress data, Xbox/Store data, and things that should be handled by the app itself are reported for information only — never auto-deleted.

### What it never automatically deletes

- Chat histories and received files (QQ, WeChat, etc.)
- Editing drafts/projects (Jianying/CapCut, Adobe, DaVinci Resolve, etc.)
- Game saves, screenshots, workshop content, and game installations
- Browser cookies, logins, history, bookmarks, local storage, IndexedDB, and Service Worker `Database`
- Office/OneNote documents and unsynchronized files
- Windows installation/repair data, installer caches, `WinSxS`, `Windows.old`, recovery images
- System settings, registry, services, scheduled tasks; CacheSluice never kills processes or elevates automatically

Rules that could touch app-adjacent data are marked **sensitive** and are only included in Deep cleanup. Protected paths and all of the above are enforced in code (`lib/PathGuard.ps1`) and covered by tests.

## Safety model

- **Read-only by default:** no deletion without choosing `2`/`3` or passing `-Apply`.
- **One-key confirmation:** the menu only accepts `1`/`2`/`3`/`4`; no y/n prompts, no mouse input, no extra typing.
- **Run-aware:** if a relevant application is running, its rule is skipped; locked files are skipped; nothing is force-unlocked or force-killed.
- **Path guard:** protected roots, reparse-point/junction protection, hard-coded protected user directories, and C: drive boundary checks.
- **No external cleaners:** the engine runs in-process. It does not call DISM, cleanmgr, powercfg, vssadmin, pnputil, wevtutil, nvidia-smi, or download anything.
- **No system modification:** no registry writes, no startup entries, no services, no scheduled tasks, no automatic elevation.
- **Auditable:** optional JSON reports, logs, and CSV manifests; the temporary report directory of the single-file exe is removed on exit.

Deletion of cache files is irreversible. Caches are rebuilt by the applications; protected user data is excluded by design.

## Usage

Download the Windows x64 executable from [Releases](https://github.com/dxin404/CacheSluice/releases), verify its SHA-256, and double-click it:

```
1  Preview cleanable items (read-only)
2  Standard cleanup
3  Deep cleanup (includes sensitive caches)
4  Exit
```

Only press `1`–`4`; `2`/`3` execute immediately after the menu choice. Administrator-only items are skipped unless you start the executable as administrator ("Run as administrator"). Running processes are never terminated; close the app and rerun to clean its cache.

Requirements: Windows 10/11 x64 with Windows PowerShell 5.1 and .NET Framework 4.x (both are built into supported Windows versions). No installer, no network access.

### Script mode (development / advanced)

For per-file manifests, custom include/exclude, audit mode and scheduled use:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1                    # Standard preview
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1 -Profile deep      # Deep preview
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1 -Apply            # interactive once, then clean
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1 -Apply -Yes -Manifest
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1 -Audit            # read-only large-directory audit
```

`-Yes` skips sensitive rules unless they are explicitly listed with `-Include`; sensitive rules may be excluded with `-Exclude`.

## Experimental: software cache discovery GUI

The `v1.1.0` GUI preview (merged into `main` via PR #1, released as an unsigned pre-release) adds an experimental software/cache discovery prototype. It inventories installed software (registry/AppX/Start Menu), matches a versioned rule library (`config/app-rules.json`, 35 families / 106 rules), and shows high/medium-confidence cache candidates in a dark three-column WinForms GUI. Only high items are selected by default; nothing is deleted until the user confirms, and medium items are opt-in. Unknown/self-written/portable programs get no high-confidence candidates; a bounded generic fallback (depth-limited, cache-name-only, medium-confidence) can surface optional candidates for them, and the rest are counted as low-confidence. It does not scan the whole drive and makes no network requests yet.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build-gui.ps1 -Version 1.1.0
# dist\CacheSluice.Gui.exe (experimental, unsigned; separate from the v1.0.0 Store package)
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-DiscoveryTests.ps1
```

This is **not** in the v1.0.0 Store submission and is not an approved Store update. Seed rules still need real-machine validation; online rule-library updates are designed but not implemented. See [docs/CACHE_DISCOVERY.md](docs/CACHE_DISCOVERY.md).

## Build and test

From a Windows machine (PowerShell 5.1, .NET Framework 4.x):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build.ps1 -Version 1.0.0
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
```

The build embeds the PowerShell engine, menu and JSON rule files into a single C# host executable at `dist\CacheSluice.exe`; the PE version resource is set to `CacheSluice` / the requested version. No prebuilt binaries are committed. CI runs the same commands on GitHub-hosted Windows runners; see [docs/BUILDING.md](docs/BUILDING.md) and [.github/workflows/](.github/workflows/).

Current coverage: **81 executable rules** (30 Standard, 51 Deep; 11 sensitive/opt-in) and **41 guidance-only items**. See [docs/RULES.md](docs/RULES.md) for the full generated list, [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the safety model and [docs/TESTING.md](docs/TESTING.md) for verification.

## Privacy

CacheSluice has no telemetry, no network functionality, and collects no personal data. Reports do not record the computer name or user name. Locally written reports/logs stay on the user's machine; the single-file executable removes its temporary working directory on exit. See [PRIVACY.md](PRIVACY.md).

## Code signing policy

Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org).

- Authors / Committers: dxin404 ([@dxin404](https://github.com/dxin404))
- Reviewers: dxin404 ([@dxin404](https://github.com/dxin404))
- Approvers: dxin404 ([@dxin404](https://github.com/dxin404))

Signing status: **application pending — not yet submitted**; releases are unsigned until approved; see [CODE_SIGNING.md](CODE_SIGNING.md). Privacy policy: [PRIVACY.md](PRIVACY.md) — This program will not transfer any information to other networked systems unless specifically requested by the user or the person installing or operating it.

## License

[MIT](LICENSE) © 2026 CacheSluice Contributors.
