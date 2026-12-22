# CacheSluice

**CacheSluice is a free, open-source Windows tool that frees space on the C: drive by finding regenerable cache directories of installed applications and deleting only the items you confirm.** It inventories software from the registry, Start Menu and AppX, matches a versioned cache-rule library, and never scans the whole disk or touches chats, drafts, saves, logins or source code. It is a C盘清理 / C drive cache cleaner with a dark WinForms GUI and a scriptable PowerShell engine.

**中文简介：** CacheSluice（缓存闸）是一款开源的 Windows 缓存清理工具，默认清理 C 盘，也支持在本地固定盘（D/E 等）上清理已审核规则和 Steam 库中的着色器缓存。它按 49 个软件家族、165 条缓存规则定位可再生的缓存目录，按高/中/低置信度展示，并附带仅作建议的离线轻量 AI 分类提示；高置信度项默认勾选但仍需确认，中置信度项可选，低置信度项只计数不询问。程序不扫全盘、不删除聊天记录/草稿/存档/登录态，不联网、无遥测。

> **Name note:** This project was called `ClearC` until 2026-12-15 and was renamed **CacheSluice** to avoid confusion with an existing ClearC product. The GitHub repository is `CacheSluice-c-drive-cleaner`. The legacy Microsoft Store product **`ClearC` 1.0.0** (Store ID `9NJPMG5780LS`, submitted 2026-12-15) is now **in the Microsoft Store** under the old name and is not modified. A new `CacheSluice` Store product (Store ID `9N04NXJY3W`) was **submitted for certification on 2026-12-15** with the GUI 1.2.0 MSIX (validated) and, as confirmed in Partner Center on 2026-12-22, is now **in the Microsoft Store**: <https://apps.microsoft.com/detail/9N04NXJY3W>. Later local feature work (rules expansion, multi-drive, game protections, offline classifier) has not yet been submitted as a Store update.

## New capabilities in this build

- **Offline cache-safety classifier (advisory only)**: a tiny logistic-regression model (`config/cache-classifier.json`, ~1 KB; trained by `ml/train_classifier.py` on CPU) adds an `AI 建议` in each row's tooltip and in scan JSON. It never changes tier, selection or deletion permission; rule/path guards and user confirmation remain authoritative. See [docs/CLASSIFIER.md](docs/CLASSIFIER.md).
- **Expanded rule database v2**: `config/app-rules.json` now uses schema v2 (49 families / 165 rules) with `category`, `source`, `evidence`, review/expiry ordering and `never`-path validation. Added curated Electron apps (Cursor, VSCodium, Signal, Figma, GitHub Desktop, ClickUp, Linear, Trello, Mattermost, Element, Bitwarden) and game launchers (Riot Client, GOG GALAXY, EA app).
- **Other local fixed drives**: PathGuard no longer hard-codes `C:\`; it allows local fixed drives, protects every drive root/system directory, and Steam shadercache discovery follows `libraryfolders.vdf` across all local fixed Steam libraries (GUI+CLI). New rules can use `%STEAMLIBRARIES%`/`%FIXEDDRIVES%` roots. See [docs/MULTI_DRIVE_AND_GAMES.md](docs/MULTI_DRIVE_AND_GAMES.md).
- **Game player mode**: game launcher families carry `category: game` (shown as `游戏 · <name>` in the GUI), game install/workshop/userdata/downloading/temp and Saved Games areas are protected, and running Steam/game processes are skipped.

## Quick start: how do I free up C drive space with CacheSluice?

1. Get `CacheSluice.Gui.exe` directly from the repository root (it is committed at the top level) or from the [v1.2.0 pre-release](https://github.com/dxin404/CacheSluice-c-drive-cleaner/releases/tag/v1.2.0); no unzip or installer step is required.
2. Double-click `CacheSluice.Gui.exe`. The build is unsigned, so Windows SmartScreen may show “Windows protected your PC” — choose **More info → Run anyway**.
3. The GUI automatically inventories installed software and scans rule-matched cache candidates (read-only). High-confidence items are selected by default; medium-confidence items are optional and unchecked; low-confidence items are counted but not shown.
4. Review the selection and the large “selected / total size” number in the top-right **清理控制** card.
5. Click **清理所选** and confirm. Cleanup uses the same progress overlay as scanning and shows the result inline in the card (“本次清理释放 …”) — there is no result pop-up. Details stay in **清理日志**.
6. If a running app’s row is disabled, close that app and click its checkbox: the GUI re-checks the process in-process; once it has exited, the row becomes selectable. Deletion also re-scans and re-validates server-side.

Requirements: Windows 10/11 x64. The GUI uses the built-in Windows PowerShell 5.1 / .NET Framework 4.x engine in-process; no installer and no network connection are required.

SHA-256 of the current repo-root `CacheSluice.Gui.exe`: `4e615d5eb4f5017a1c08a2a94f345eb6aa34532c87e9fe5a13444663b776f01d`. (The earlier v1.2.0 GitHub pre-release asset was built before later GUI fixes; verify whichever file you download against its corresponding release notes/hash.)

### Portable console mode (advanced / legacy)

The repository also contains the original 1/2/3/4 console engine (`CacheSluice.ps1`, 81 executable rules + 41 guidance items) and its single-file build (`build\build.ps1 -Version 1.2.0` → `dist\CacheSluice.exe`). The old `v1.0.0` GitHub pre-release is the legacy ClearC-named console build.

```powershell
# read-only preview
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1
# deep preview
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1 -Profile deep
# interactive apply once
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1 -Apply
# per-file manifest / audit
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1 -Apply -Yes -Manifest
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1 -Audit
```

`-Yes` skips sensitive rules unless they are explicitly listed with `-Include`; sensitive rules may be excluded with `-Exclude`.

## FAQ

### Does CacheSluice delete system files?

No. The GUI engine only targets cache directories under `%LOCALAPPDATA%`, `%APPDATA%` and `%PROGRAMDATA%` that are named by reviewed rules, with the drive restricted to C:. It does not scan the whole drive, does not traverse reparse points/junctions, and rejects protected paths. Browser cookies, login data, history, local storage, IndexedDB, chat records, drafts, saves, Office documents and source code are excluded through rule `never` lists and global protected-path checks. The legacy console mode follows its own allowlist in `config/rules.json` and `lib/PathGuard.ps1`.

### How is CacheSluice different from Windows Disk Cleanup?

| | Windows Disk Cleanup / Storage Sense | CacheSluice GUI 1.2.0 |
|---|---|---|
| Primary target | Windows temp/update/OS leftovers and Recycle Bin (varies by Windows version) | Per-application cache directories of installed software (browsers, Electron apps, GPU drivers, game launchers, dev package managers, media tools) |
| Discovery | OS-maintained cleanup categories | Registry/Start Menu/AppX inventory + 35 app families / 106 reviewed rules + bounded generic cache-name fallback |
| Confidence model | Not applicable | High / medium / low; high items are preselected but require confirmation; medium is opt-in; low is counted only |
| User data | OS categories | Explicit never-lists protect cookies, logins, history, local storage, IndexedDB, chat data, drafts, saves and similar user data |
| Whole-disk scan | No | No (bounded rule paths; generic fallback max depth 3, 2 s, 60 candidates) |
| Network / telemetry | OS-dependent | None in the current build; no telemetry, no upload |
| Extensibility | OS updates | Versioned JSON rule library in `config/app-rules.json`; online rule updates are not implemented yet |

They are complementary: Disk Cleanup handles Windows-managed categories; CacheSluice targets regenerable caches that Windows does not know about. CacheSluice does not clean the registry, cannot replace Windows system-file maintenance, and runs no background service.

### How does CacheSluice work?

1. **Inventory** — read-only software inventory from registry uninstall entries, Start Menu `.lnk`, and AppX package metadata.
2. **Match** — strong anchors (executable + valid signer, registry display name + publisher, AppX identity) identify app families; weak anchors only downgrade candidates.
3. **Candidate discovery** — expand reviewed relative rule paths only; a bounded generic fallback (cache-like directory names; max depth 3, 2 s time budget, 60 candidates) can surface unknown apps as **medium** only.
4. **Grade** — high requires strong identity + reviewed rule + not expired + required markers (direct or nested 1–2 levels) + safe path. Running apps stay high in tier but are disabled and not deletable. Medium covers weak identity, missing marker, expired rule, unmatched leftovers and generic matches.
5. **Confirm and delete** — deletion re-runs discovery, verifies keys/tier/safety/running state and re-checks each path; running or unsafe keys are skipped. A cache item deleted is gone permanently; applications rebuild caches.

### Does it send any data or require an account?

No. The current version has no telemetry, no network requests, no account, and no upload. Scans, rules, `_lastLog` and reports stay local. Reading [PRIVACY.md](PRIVACY.md) and [SECURITY.md](SECURITY.md) is recommended.

### What if the tool reports “0 files / 0 B” deleted?

The inline card and **清理日志** show the reason. Common causes: files are still open in an application (close it and retry), a permission/security-software block, or the cache disappeared between scan and cleanup. When this repository is launched from an automation background job, the sandbox may deny file deletion to child processes; launch it normally by double-clicking the exe. The backend also refuses keys that are no longer present or non-deletable.

### Is CacheSluice signed? Is it on the Microsoft Store?

- GitHub builds are **unsigned** pre-releases; Windows SmartScreen may warn. Code-signing via SignPath Foundation is prepared but not submitted; see [CODE_SIGNING.md](CODE_SIGNING.md).
- The legacy Microsoft Store product **ClearC 1.0.0** (Store ID `9NJPMG5780LS`) is now in the Microsoft Store under its old name. The new `CacheSluice` Store product (Store ID `9N04NXJY3W`) is also **in the Microsoft Store** (Partner Center status confirmed 2026-12-22): <https://apps.microsoft.com/detail/9N04NXJY3W>. Local feature work after the approved submission is not yet a Store update; see [docs/STORE.md](docs/STORE.md).

### What are the measured facts?

Measured on 2026-12-15 on the maintainer's Windows 11 test machine (hardware- and install-dependent, not a general benchmark): single-file GUI exe 323,072 bytes (about 316 KB); rule library 35 app families / 106 rules; inventory 192 installed apps; scan result 7 high items (~342.8 MB, including 3 running Edge items that were disabled), 61 medium items (~1.84 GB, 58 of them generic fallback), 124 low-confidence apps ignored; GUI scan about 8–10 seconds including the bounded generic fallback. Test suites: `tests/Run-Tests.ps1` PASS=394, `tests/Run-DiscoveryTests.ps1` PASS=27. Individual app rules are schema/fixture-tested, not proven for every app version; long-tail rules are mostly medium.

## What it never automatically deletes

- Chat histories and received files (QQ, WeChat, etc.)
- Editing drafts/projects (Jianying/CapCut, Adobe, DaVinci Resolve, etc.)
- Game saves and user documents
- Browser cookies, passwords, autofill, history, bookmarks, local storage, IndexedDB
- Office/OneNote documents and account data
- Installer/repair data, system recovery data, Windows system files

Regenerable caches are rebuilt by the applications. Deletion is irreversible; nothing is deleted until you confirm.

## Safety model

- **C: only; bounded roots** — GUI: `%LOCALAPPDATA%`, `%APPDATA%`, `%PROGRAMDATA%`; no full-disk scan, no recursive enumeration of user profile roots, no junction/reparse traversal.
- **Allowlisted roots + path guard** — every candidate and deletion is re-checked against `Test-ClearCPathAllowed` and protected-path lists.
- **Confirm before delete** — high items are preselected but require the confirmation dialog; medium items are unchecked by default; low items are never prompted.
- **Never-lists** — per-rule exclusions plus global protected paths; browser identities and session data are not removed.
- **Running apps** — never terminated; their items are disabled and skipped. Clicking a running row re-checks process state locally.
- **Backend re-validation** — cleanup re-scans, matches selected keys only, rejects non-deletable/unsafe/path-escaped keys; never trusts paths from the UI.
- **No external processes** — the GUI hosts a PowerShell runspace in-process; it does not spawn cleaners, DISM, cleanmgr, cmd or PowerShell child processes; no elevation.

See [docs/CACHE_DISCOVERY.md](docs/CACHE_DISCOVERY.md), [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [lib/Discovery.ps1](lib/Discovery.ps1).

## Build, test and verification

From Windows PowerShell 5.1 / .NET Framework 4.x:

```powershell
# GUI preview (single exe)
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build-gui.ps1 -Version 1.2.0
# console single exe
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build.ps1 -Version 1.2.0
# tests
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-DiscoveryTests.ps1
```

Builds embed the PowerShell engine/scripts and rule JSON into a single C# host: `dist\CacheSluice.Gui.exe` and `dist\CacheSluice.exe`. A convenience copy of the GUI executable is committed at the repository root (`CacheSluice.Gui.exe`) so users can download and run it directly; CI also builds and verifies PE metadata/hash on GitHub-hosted Windows runners; see [docs/BUILDING.md](docs/BUILDING.md), [docs/TESTING.md](docs/TESTING.md) and [.github/workflows/](.github/workflows/).

Coverage: **81 executable console rules** (30 Standard, 51 Deep; 11 sensitive/opt-in), **41 guidance-only items**, and the GUI's **35 app families / 106 cache rules** plus bounded generic fallback. Full lists: [docs/RULES.md](docs/RULES.md), [config/app-rules.json](config/app-rules.json).

## Privacy

CacheSluice has no telemetry, no network functionality, and collects no personal data. Reports do not record the computer name or user name. Locally written reports/logs stay on the machine; temporary working directories are removed on exit. See [PRIVACY.md](PRIVACY.md).

## Citation and machine-readable metadata

- [CITATION.cff](CITATION.cff) — structured citation metadata (version, authors, keywords, license).
- [llms.txt](llms.txt) — compact documentation map for AI assistants and answer engines.
- [robots.txt](robots.txt) — explicit allow list for AI/search crawlers when this repository is served as a site/mirror. GitHub's own `https://github.com/robots.txt` governs github.com pages and is not controlled by this repository.

If you cite CacheSluice, use the canonical name **CacheSluice** and link to <https://github.com/dxin404/CacheSluice-c-drive-cleaner>.

## Code signing policy

Free code signing intended via [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org).

- Authors / Committers: dxin404 ([@dxin404](https://github.com/dxin404))
- Reviewers: dxin404 ([@dxin404](https://github.com/dxin404))
- Approvers: dxin404 ([@dxin404](https://github.com/dxin404))

Signing status: **application pending — not yet submitted**; releases are unsigned until approved; see [CODE_SIGNING.md](CODE_SIGNING.md). Privacy policy: [PRIVACY.md](PRIVACY.md) — This program will not transfer any information to other networked systems unless specifically requested by the user or the person installing or operating it.

## License

[MIT](LICENSE) © 2026 CacheSluice Contributors.
