# CacheSluice

**CacheSluice is a free, open-source Windows tool that frees space by finding regenerable cache directories of installed applications and deleting only the items you confirm.** It inventories software from the registry, Start Menu and AppX, matches a versioned cache-rule library, and never scans the whole disk or touches chats, drafts, saves, logins or source code. It works on all ready local fixed drives (C:, D:, ...), not only C:, and ships as a dark WinForms GUI plus a scriptable PowerShell engine (C盘清理 / C drive cache cleaner).

**中文简介：** CacheSluice（缓存闸）是一款开源的 Windows 缓存清理工具，默认清理 C 盘，也支持在本地固定盘（D/E 等）上清理已审核规则和 Steam 库中的着色器缓存。它按 49 个软件家族、165 条缓存规则定位可再生的缓存目录，按高/中/低置信度展示，并附带仅作建议的离线轻量 AI 分类提示；高置信度项默认勾选但仍需确认，中置信度项可选，低置信度项只计数不询问。程序不扫全盘、不删除聊天记录/草稿/存档/登录态，不联网、无遥测。

> **Name note:** This project was called `ClearC` until 2026-12-15 and was renamed **CacheSluice** to avoid confusion with an existing ClearC product. The GitHub repository is `CacheSluice-c-drive-cleaner`. The legacy Microsoft Store product **`ClearC` 1.0.0** (Store ID `9NJPMG5780LS`, submitted 2026-12-15) is now **in the Microsoft Store** under the old name and is not modified. A new `CacheSluice` Store product (Store ID `9N04NXJY3W`) was **submitted for certification on 2026-12-15** with the GUI 1.2.0 MSIX (validated) and, as confirmed in Partner Center on 2026-12-22, is now **in the Microsoft Store**: <https://apps.microsoft.com/detail/9N04NXJY3W>. A 1.3.0 Store update (rules expansion, multi-drive, game protections, offline classifier and experimental Beta compression/content analysis) was **submitted for certification on 2026-12-22** (Submission 2); the Store currently serves the 1.2.0 package until certification passes and publishes automatically. No approval of 1.3.0 is claimed yet.

## New capabilities in this build

- **Offline cache-safety classifier (advisory only)**: a tiny logistic-regression model (`config/cache-classifier.json`, ~1 KB; trained by `ml/train_classifier.py` on CPU) adds an `AI 建议` in each row's tooltip and in scan JSON. It never changes tier, selection or deletion permission; rule/path guards and user confirmation remain authoritative. See [docs/CLASSIFIER.md](docs/CLASSIFIER.md).
- **Dynamic compression (Beta) + KB content recognition (standard, advisory-only)**: the right-hand **“实验性功能（Beta）”** card contains only dynamic NTFS transparent compression (`FSCTL_SET_COMPRESSION`), default off, with an opt-in confirmation and a second confirmation for compress/decompress; it skips never/protected/user-data/EFS/sparse/locked files, measures real on-disk gain, rolls back when gain ≤ 4 KB and writes a per-file journal for undo. Content recognition is enabled on every GUI scan/delete/compress selection, local in-process C# using `config/cache-content-cnn.json` (v3.1 `cache-cnn-2026.12.24-v3.1`, 56,569 bytes stripped; synthetic-data metrics — **not** real-world accuracy) and is **advisory only**: it never changes `Deletable`/`Tier`/keys and never blocks cleanup (`ContentVeto` is always false). The synthetic-only model misclassifies many real cache files as user_data, so a hard veto would make deletion practically impossible; rule matching, never lists, PathGuard, running-process checks and file-name user-data filters remain the hard protections. Missing/corrupt models or read/inference failures return neutral. See [docs/EXPERIMENTAL_AI_COMPRESS.md](docs/EXPERIMENTAL_AI_COMPRESS.md), [docs/CONTENT_CNN.md](docs/CONTENT_CNN.md), [docs/CONTENT_CNN_EVAL.md](docs/CONTENT_CNN_EVAL.md) and [ml/README.md](ml/README.md).
- **Expanded rule database v2**: `config/app-rules.json` now uses schema v2 (49 families / 165 rules) with `category`, `source`, `evidence`, review/expiry ordering and `never`-path validation. Added curated Electron apps (Cursor, VSCodium, Signal, Figma, GitHub Desktop, ClickUp, Linear, Trello, Mattermost, Element, Bitwarden) and game launchers (Riot Client, GOG GALAXY, EA app).
- **Other local fixed drives**: PathGuard no longer hard-codes `C:\`; it allows local fixed drives, protects every drive root/system directory, and Steam shadercache discovery follows `libraryfolders.vdf` across all local fixed Steam libraries (GUI+CLI). New rules can use `%STEAMLIBRARIES%`/`%FIXEDDRIVES%` roots. See [docs/MULTI_DRIVE_AND_GAMES.md](docs/MULTI_DRIVE_AND_GAMES.md).
- **Game player mode**: game launcher families carry `category: game` (shown as `游戏 · <name>` in the GUI), game install/workshop/userdata/downloading/temp and Saved Games areas are protected, and running Steam/game processes are skipped.

## Quick start: how do I free up C drive space with CacheSluice?

1. Get `CacheSluice.Gui.exe` (GUI) or `CacheSluice.exe` (console 1/2/3/4 engine) directly from the repository root (both committed at the top level, current v1.3.6; clean selected executes directly without confirmation; content recognition is standard, advisory-only (never blocks cleanup); experimental card keeps only dynamic compression) or from the [v1.3.6 pre-release](https://github.com/dxin404/CacheSluice-c-drive-cleaner/releases/tag/v1.3.6) (latest published pre-release, which attaches **both** exes plus the MSIX and SHA256SUMS); no unzip or installer step is required. The Microsoft Store status as of the 2026-12-22 Partner Center check was: 1.2.0 live, 1.3.0 Store update submitted for certification; 1.3.1–1.3.6 have not been submitted to the Store.
2. Double-click `CacheSluice.Gui.exe`. GitHub builds are unsigned, so Windows SmartScreen may show “Windows protected your PC” — choose **More info → Run anyway**.
3. The GUI automatically inventories installed software and scans rule-matched cache candidates (read-only). High-confidence items are selected by default; medium-confidence items are optional and unchecked; low-confidence items are counted but not shown.
4. Review the selection and the large “selected / total size” number in the top-right **清理控制** card.
5. Click **清理所选** to clean directly (no second confirmation dialog; review the selection first — deletion is not recoverable). Cleanup uses the same progress overlay as scanning and shows the result inline in the card (“本次清理释放 …”) — there is no result pop-up. Details stay in **清理日志**.
6. If a running app’s row is disabled, close that app and click its checkbox: the GUI re-checks the process in-process; once it has exited, the row becomes selectable. Deletion also re-scans and re-validates server-side.

Requirements: Windows 10/11 x64. The GUI uses the built-in Windows PowerShell 5.1 / .NET Framework 4.x engine in-process; no installer and no network connection are required.

SHA-256 of the current repo-root `CacheSluice.Gui.exe` (v1.3.6, 522,240 bytes): `547998dd5150be22d367a0cd478f6a9112ae2f77e6d4f025eba1bbebd9f2b7f5`; repo-root console `CacheSluice.exe` (v1.3.6, 384,512 bytes): `61a0e1f93c9c8f339da6ae40eec2b40eb97648ee22017a009f18f535737e6f46`. (The published v1.3.1 pre-release GUI exe — SHA-256 `24876c9dcd113539b6e912e4ee22474d62a29a7b242ac19cd0f4a132b3343102` — the v1.3.0 GitHub pre-release asset — SHA-256 `dd2a6eff78ef145f18bf5d96bbc050d3678e64b789601d5d36c74c8bef012e42` — and the earlier v1.2.0 assets predate this upgrade; verify whichever file you download against its corresponding release notes/hash.)

### Content recognition (standard) and experimental dynamic compression (Beta)

The current GUI build (v1.3.6) auto-enables content recognition on every scan and on delete/compress selections. The **“实验性功能（Beta）”** card at the bottom of the right column now contains **only dynamic compression** (NTFS transparent compression), which remains off by default and still requires confirmation to enable and for each compress/decompress action. The old bottom yellow “实验性功能默认关闭（Beta）” status line was removed.

- **Content recognition**: local read-only model, samples at most 4 KB per file and ≤12 files per candidate; **advisory only** — it never changes `Deletable`, `Tier`, keys or `Reason`, and never blocks cleanup (`ContentVeto` is always false). It shows a “内容识别提示” row/tooltip warning (“仅提示，不阻止清理”); `never` lists, PathGuard, running-app skips, permission checks and file-level user-data name filters remain the hard protections. Missing/corrupt models or read/inference failures degrade to neutral (never clean). The model is trained only on synthetic data (`ml/gen_content_dataset.py`) and frequently misclassifies real cache files as user_data; therefore its output is a hint only.
- **Clean directly**: clicking **清理所选** now executes cleanup immediately without a second confirmation dialog; review the selected items first because deletion is not recoverable. Deletion still re-scans and re-validates server-side.
- **Dynamic compression (Beta)**: tick the compression checkbox → warning dialog (default **No**) → select cache rows and click **压缩所选** / **解压所选** → second warning confirmation (default **No**). Experimental misjudgement/data/compatibility/performance risk; NTFS compression is transparent to apps but may affect some programs. **解压所选** removes the attribute; journal undo (`Invoke-CacheSluiceCompressionUndo`, default `%LOCALAPPDATA%\CacheSluice\compression-journal.jsonl`, persists local paths until deleted) is available; deleting/ignoring `config/cache-content-cnn.json` makes content analysis neutral.
- **Data / privacy**: synthetic dataset and training scripts live in `ml/` (reproducible frozen v3 dataset written and retained outside the repo at `D:\CacheSluiceCNNWork\v3\dataset`; do not delete); inference is entirely local in-process, reads at most 4 KB per sampled file (≤12 files per candidate), never uploads and writes no content to logs. The compression journal stores local paths for undo; delete `%LOCALAPPDATA%\CacheSluice\compression-journal.jsonl` to clear it.
- **Enforcement**: the GUI selection carries `enableContent=true`; delete and compress re-run content analysis with the same setting for a consistent read-only hint, but content evidence never vetoes/skips a candidate (advisory only). Stale content-analysis keys without that proof are rejected. Deletion and compression share one global user-data policy (cookies/login data/history/bookmarks/Local Storage/IndexedDB/Saved Games, `*.sav`, `*.docx`, `*.xlsx`, `*.pptx`, `*.pdf`, `*.txt`, `*.kdbx`, `*.pst`, `*.ost`), applied to file names and path segments (including the candidate root segment).
- **Measured (synthetic locked test only, v3.1, 1,336 samples, raw-template + family holdout, 3 seeds; frozen dataset logicalHash `dd20b936…`, artifactHash `7dac251a…`, two independent processes identical)**: three-group comparison plus feature-branch ablations with independent calibration split. Group-mean class/safety accuracy: feature-only (deployed) **0.6407/0.6048** (severe 0, non-block 0, keyword-cache clean 0.8553, short-cache clean 0.4324), pure 1D CNN 0.6325/0.5484 (22.00 severe), hybrid 0.6400/0.5734; feature-nokw (no keyword features) 0.4918/0.3361 (cache→clean 0); feature-kwdrop 0.6265/0.5586 (non-block 35.67). Feature-only retained; keyword/short-cache false veto remains (14.47% / 56.76% blocked) because no ablation or threshold change removed it while keeping severe=0/non-block=0 — documented as a known limitation. Deployed model: user_data 400/400 block (0 clean, 0 review; 95% upper bound 0.75%), cache→clean 348/738 (47.15%), unknown→review 60/198 (30.30%), review precision 0.37, class 64.07% / safety 60.48%; model 56,569 bytes (stripped; per-channel int8; feature-only, cascade disabled); parity 5e-7. **Synthetic-only — not real-world accuracy**; raw-template holdout leaves whole formats unseen (worst raw-template groups 0%). See [docs/CONTENT_CNN_EVAL.md](docs/CONTENT_CNN_EVAL.md) and [docs/CONTENT_CNN_FREEZE.json](docs/CONTENT_CNN_FREEZE.json).

### Portable console mode (advanced / legacy)

The repository also contains the original 1/2/3/4 console engine (`CacheSluice.ps1`, 81 executable rules + 41 guidance items) and its single-file build (`build\build.ps1 -Version 1.3.6` → `dist\CacheSluice.exe`). The old `v1.0.0` GitHub pre-release is the legacy ClearC-named console build.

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

No. The GUI engine targets cache directories named by reviewed rules under `%LOCALAPPDATA%`, `%APPDATA%`, `%PROGRAMDATA%`, `%FIXEDDRIVES%` and `%STEAMLIBRARIES%` on ready **local fixed drives** (C:, D:, ...; network/removable drives are rejected). It does not scan the whole drive, does not traverse reparse points/junctions, and rejects protected paths. Browser cookies, login data, history, local storage, IndexedDB, chat records, drafts, saves, Office/text/PDF files and source code are excluded through rule `never` lists, shared global user-data name/extension checks (deletion and compression) and protected-path checks. The legacy console mode follows its own allowlist in `config/rules.json` and `lib/PathGuard.ps1`.

### How is CacheSluice different from Windows Disk Cleanup?

| | Windows Disk Cleanup / Storage Sense | CacheSluice GUI 1.3.6 |
|---|---|---|
| Primary target | Windows temp/update/OS leftovers and Recycle Bin (varies by Windows version) | Per-application cache directories of installed software (browsers, Electron apps, GPU drivers, game launchers, dev package managers, media tools) |
| Discovery | OS-maintained cleanup categories | Registry/Start Menu/AppX inventory + 49 app families / 165 reviewed rules + bounded generic cache-name fallback |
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
5. **Confirm and delete** — deletion re-runs discovery, verifies keys/tier/safety/running state and re-checks each path and the candidate's processes per item right before acting; running, content-vetoed or unsafe keys are skipped. If content recognition was enabled at scan time, the selection carries `enableContent` and the rescan re-runs content analysis with the same setting. A cache item deleted is gone permanently; applications rebuild caches.

### Does it send any data or require an account?

No. The current version has no telemetry, no network requests, no account, and no upload. Scans, rules, `_lastLog` and reports stay local. Reading [PRIVACY.md](PRIVACY.md) and [SECURITY.md](SECURITY.md) is recommended.

### What if the tool reports “0 files / 0 B” deleted?

The inline card and **清理日志** show the reason. Common causes: files are still open in an application (close it and retry), a permission/security-software block, or the cache disappeared between scan and cleanup. When this repository is launched from an automation background job, the sandbox may deny file deletion to child processes; launch it normally by double-clicking the exe. The backend also refuses keys that are no longer present or non-deletable.

### Is CacheSluice signed? Is it on the Microsoft Store?

**Signing matrix (which artifact is signed by whom):**

| Artifact | Signer / status |
|---|---|
| GitHub `CacheSluice.Gui.exe` (root / pre-release GUI) | **Unsigned**; Windows SmartScreen may warn |
| GitHub console `CacheSluice.exe` (release asset) | **Unsigned** until the SignPath Foundation application is approved; once approved, only this console PE is configured to be signed by SignPath (`.signpath/artifact-configuration.xml`, `release.yml`) |
| Microsoft Store MSIX (contains `CacheSluice.Gui.exe`) | **Signed by Microsoft Store** on submission; the uploaded MSIX is unsigned |
| SignPath scope | Console `CacheSluice.exe` **only**; the GUI exe and MSIX are not in the SignPath artifact configuration |

- A SignPath Foundation application was submitted on 2026-12-22 and is awaiting review; GitHub releases remain unsigned until a signed release is published; see [CODE_SIGNING.md](CODE_SIGNING.md).
- The legacy Microsoft Store product **ClearC 1.0.0** (Store ID `9NJPMG5780LS`) is now in the Microsoft Store under its old name. The new `CacheSluice` Store product (Store ID `9N04NXJY3W`) is also **in the Microsoft Store** (Partner Center status confirmed 2026-12-22): <https://apps.microsoft.com/detail/9N04NXJY3W>. A 1.3.0 Store update (package 1.3.0.0) was **submitted for certification on 2026-12-22 and is awaiting certification**; the Store continues to serve 1.2.0 until it passes. The 1.3.1 audit-fix, 1.3.2 CNN v2, 1.3.3 content-model v3, 1.3.4 v3.1, 1.3.5 GUI/content-flow and 1.3.6 advisory-content builds are published as unsigned GitHub pre-releases but have not been submitted to the Store; see [docs/STORE.md](docs/STORE.md).

### What are the measured facts?

Measured on 2026-12-24 on the maintainer's Windows 11 test machine (hardware- and install-dependent, not a general benchmark): single-file GUI exe **522,240 bytes** (v1.3.6); console exe **384,512 bytes**; rule library 49 app families / 165 rules; experimental content model 56,569 bytes (55.24 KB stripped deploy file; feature-only v3.1 fallback with the 1D CNN/cascade available as an experimental increment); v3.1 synthetic locked-test (1,336 samples, raw-template holdout, 3 seeds, frozen reproducible dataset): feature-only group mean class/safety 0.6407/0.6048 (deployed seed 0.6407/0.6048; user_data 400/400 block, 0 clean; cache→clean 348/738; unknown→review 60/198; keyword-cache clean 85.53%; short-cache clean 43.24%); pure 1D CNN 0.6325/0.5484 (22.00 severe); hybrid 0.6400/0.5734; feature-nokw 0.4918/0.3361; feature-kwdrop 0.6265/0.5586; C# cold inference avg <1 ms (feature-only); test suites v1.3.6: `Run-Tests.ps1` PASS=418, `Run-DiscoveryTests.ps1` PASS=41, `Run-CompressionTests.ps1` PASS=71 (SKIP=0), `Run-ContentCnnTests.ps1` PASS=156 (SKIP=0 with `CACHESLUICE_PYTHON`) (all FAIL=0; EFS skip branch not exercised). Earlier scan measurements (2026-12-15): inventory 192 installed apps; scan result 7 high items (~342.8 MB, including 3 running Edge items that were disabled), 61 medium items (~1.84 GB, 58 of them generic fallback), 124 low-confidence apps ignored; GUI scan about 8–10 seconds including the bounded generic fallback. Individual app rules are schema/fixture-tested, not proven for every app version; long-tail rules are mostly medium.

## What it never automatically deletes

- Chat histories and received files (QQ, WeChat, etc.)
- Editing drafts/projects (Jianying/CapCut, Adobe, DaVinci Resolve, etc.)
- Game saves and user documents
- Browser cookies, passwords, autofill, history, bookmarks, local storage, IndexedDB
- Office/OneNote documents and account data
- Installer/repair data, system recovery data, Windows system files

Regenerable caches are rebuilt by the applications. Deletion is irreversible; nothing is deleted until you confirm.

## Safety model

- **Local fixed drives only; bounded roots** — GUI: reviewed rule roots under `%LOCALAPPDATA%`, `%APPDATA%`, `%PROGRAMDATA%`, `%FIXEDDRIVES%` and `%STEAMLIBRARIES%`; no full-disk scan, no recursive enumeration of user profile roots, no junction/reparse traversal, network/removable drives rejected.
- **Allowlisted roots + path guard** — every candidate and deletion is re-checked against `Test-CacheSluicePathAllowed` and protected-path lists; each drive root/system directory is protected.
- **Confirm before delete** — high items are preselected but require the confirmation dialog; medium items are unchecked by default; low items are never prompted.
- **Never-lists + shared user-data policy** — per-rule exclusions, global protected paths and the shared global user-data file-name/extension policy (cookies/login data/history/bookmarks/Local Storage/IndexedDB/Saved Games, `*.sav`, `*.docx`, `*.xlsx`, `*.pptx`, `*.pdf`, `*.txt`, `*.kdbx`, `*.pst`, `*.ost`) apply to both deletion and compression, including the candidate root segment.
- **Running apps** — never terminated; their items are disabled and skipped. Clicking a running row re-checks process state locally; the backend also refreshes the process snapshot per item right before deleting/compressing.
- **Backend re-validation** — cleanup re-scans, matches selected keys only, rejects non-deletable/unsafe/path-escaped keys and content-vetoed candidates, re-runs content analysis when the selection says it was enabled, and never trusts paths from the UI.
- **No external processes** — the GUI hosts a PowerShell runspace in-process; it does not spawn cleaners, DISM, cleanmgr, cmd or PowerShell child processes; no elevation.
- **Test hooks are not a security boundary** — `CACHESLUICE_TEST_*` environment overrides (fixed drives, fake processes, volume info, audit roots) are honored only when `CACHESLUICE_TEST_HARNESS=1` is also set, and are intended for the test fixtures only.

See [docs/CACHE_DISCOVERY.md](docs/CACHE_DISCOVERY.md), [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [lib/Discovery.ps1](lib/Discovery.ps1).

## Build, test and verification

From Windows PowerShell 5.1 / .NET Framework 4.x:

```powershell
# version comes from version.json (currently 1.3.6); -Version is optional and must match it
# GUI preview (single exe)
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build-gui.ps1 -Version 1.3.6
# console single exe
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build.ps1 -Version 1.3.6
# tests (four suites; set CACHESLUICE_PYTHON to a Python 3 with numpy for the content suite)
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-AllTests.ps1
# individual suites:
#   tests\Run-Tests.ps1, tests\Run-DiscoveryTests.ps1, tests\Run-CompressionTests.ps1, tests\Run-ContentCnnTests.ps1
# build the GUI first, then pack the Store MSIX (staged under TEMP; tracked msix/ stays clean)
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\msix.ps1 -Version 1.3.6
```

Builds embed the PowerShell engine/scripts and rule JSON into a single C# host: `dist\CacheSluice.Gui.exe` and `dist\CacheSluice.exe`. A convenience copy of the GUI executable is committed at the repository root (`CacheSluice.Gui.exe`) so users can download and run it directly; CI also builds and verifies PE metadata/hash on GitHub-hosted Windows runners; see [docs/BUILDING.md](docs/BUILDING.md), [docs/TESTING.md](docs/TESTING.md) and [.github/workflows/](.github/workflows/).

Coverage: **81 executable console rules** (30 Standard, 51 Deep; 11 sensitive/opt-in), **41 guidance-only items**, and the GUI's **49 app families / 165 cache rules** plus bounded generic fallback. Full lists: [docs/RULES.md](docs/RULES.md), [config/app-rules.json](config/app-rules.json).

## Privacy

CacheSluice has no telemetry, no network functionality, and collects no personal data. Cleaning uses file metadata and paths by default; the opt-in experimental content recognition reads at most 4 KB per sampled file locally (never uploaded or written to logs). Reports/manifests have no separate host/user fields, but local absolute paths can include the Windows user name or profile path, so review reports before sharing. Locally written reports/logs stay on the machine; temporary working directories are removed on exit. The experimental compression journal persists at `%LOCALAPPDATA%\CacheSluice\compression-journal.jsonl` (delete it to clear). See [PRIVACY.md](PRIVACY.md).

## Citation and machine-readable metadata

- [CITATION.cff](CITATION.cff) — structured citation metadata (version, authors, keywords, license).
- [llms.txt](llms.txt) — compact documentation map for AI assistants and answer engines.
- [robots.txt](robots.txt) — explicit allow list for AI/search crawlers when this repository is served as a site/mirror. GitHub's own `https://github.com/robots.txt` governs github.com pages and is not controlled by this repository.

If you cite CacheSluice, use the canonical name **CacheSluice** and link to <https://github.com/dxin404/CacheSluice-c-drive-cleaner>.

## Code signing policy

Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by [SignPath Foundation](https://signpath.org).

- Authors / Committers: dxin404 ([@dxin404](https://github.com/dxin404))
- Reviewers: dxin404 ([@dxin404](https://github.com/dxin404))
- Approvers: dxin404 ([@dxin404](https://github.com/dxin404))

Signing status: **application submitted 2026-12-22; awaiting SignPath review**; releases are unsigned until approved. SignPath scope is the console `CacheSluice.exe` only (see the signing matrix above); see [CODE_SIGNING.md](CODE_SIGNING.md). Privacy policy: [PRIVACY.md](PRIVACY.md) — This program will not transfer any information to other networked systems unless specifically requested by the user or the person installing or operating it.

## License

[MIT](LICENSE) © 2026 CacheSluice Contributors.
