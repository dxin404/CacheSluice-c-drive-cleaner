# Testing

Current suite counts for v1.3.4 (2026-12-24, Windows 11 NTFS): **418 + 41 + 70 + 159 = 688 checks**, FAIL=0, SKIP=0 (content suite run with `CACHESLUICE_PYTHON` + `CACHESLUICE_REQUIRE_PYTHON=1`; EFS skip branch not exercised).

Run all four suites with the CI wrapper (recommended):

```powershell
# set CACHESLUICE_PYTHON to a Python 3 with numpy (or have `python`/`py` on PATH)
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-AllTests.ps1
```

CI sets `CACHESLUICE_PYTHON` from `actions/setup-python` and `CACHESLUICE_REQUIRE_PYTHON=1`; with the requirement flag, a missing/unusable Python is a **FAIL** (not a silent SKIP). Test-harness environment overrides (`CACHESLUICE_TEST_FIXED_DRIVES`, `CACHESLUICE_TEST_STEAM_LIBRARIES`, `CACHESLUICE_TEST_VOLUME_FS`, `CACHESLUICE_TEST_DRIVE_TYPE`, `CACHESLUICE_IGNORE_REAL_PROCESSES`, `CACHESLUICE_FAKE_PROCESSES`, `CACHESLUICE_FAKE_PENDING`, `CACHESLUICE_AUDIT_*`) are honored **only** when `CACHESLUICE_TEST_HARNESS=1` is also set; tests cover that gating. These hooks are test seams, **not a security boundary**.

## Synthetic test suite (`Run-Tests.ps1`)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
```

The suite creates a disposable fixture under `%TEMP%` and redirects `LOCALAPPDATA`, `APPDATA`, `PROGRAMDATA`, `WINDIR`, `USERPROFILE` and a synthetic `CROOT` to it. It never scans or deletes real caches.

Coverage includes:

- read-only preview makes no changes; Standard/Deep separation; sensitive rules skipped by `-Yes` unless explicitly included;
- protected workspaces and saves (chat data, editing drafts, game saves, browser identity, Service Worker `Database`, IndexedDB, cookies);
- reparse-point/junction escape, read-only files, locked files, >260-character paths;
- age thresholds and active-temp skipping; pending reboot/admin/process guards (including fresh per-target process snapshots);
- audit read-only behavior; include/exclude validation; recycle-bin parameter gating;
- idempotent re-runs; manifest CSV output; report field privacy (no `host`/`user` fields; absolute paths may contain the Windows user name, see PRIVACY.md);
- static scan: no external process/network primitives in shipped PowerShell scripts **or** the C# host files (`GuiHost.cs`, `Host.cs`, `ContentCnn.cs`, `NtfsCompression.cs`);
- privacy scan: repository text files contain no local maintainer username or local DSH runtime path (the scanned literals are assembled at runtime so the test file itself does not contain them; binary/generated caches and `__pycache__` are skipped);
- version single source: `version.json` equals Engine/PathGuard/GuiHost constants, MSIX manifest, README hash and root GUI ProductVersion;
- test-hook harness gating and `-Fresh` process snapshot semantics;
- locked rule counts (81 console rules / 41 guidance items);
- generic rules: browser caches, Firefox, VS Code family, teams/telegram/dingtalk, game launchers, updater installers, tokens such as `%PROGRAMFILES%`.

## Discovery, experimental compression and content-CNN suites

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-DiscoveryTests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-CompressionTests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-ContentCnnTests.ps1
```

- `Run-DiscoveryTests.ps1` — synthetic cache-rule discovery, multi-drive/Steam, classifier and never/relative-path fixtures; shared user-data deletion policy (docx/txt/pdf/sav/Local Storage, candidate root segment); generic candidate preservation; `minEngineVersion` rejection; rule DB locked to 49 families / 165 rules; Steam test-override harness gating.
- `Run-CompressionTests.ps1` — experimental NTFS transparent compression: real compress/decompress roundtrip on a fixed NTFS temp fixture, measured savings, rollback when gain ≤ threshold, journal undo, never/protected/user-data exclusion (including `*.txt`, `*.pdf`, `*.sav` and candidate root name segment), locked file (`ERROR_SHARING_VIOLATION`), sparse file, junction escape, EFS skip path (not exercised at runtime because creating an EFS file requires a certificate; the guard is implemented in `NtfsCompression.SetCompression`), simulated non-NTFS/non-fixed volume rejection via `CACHESLUICE_TEST_VOLUME_FS`/`CACHESLUICE_TEST_DRIVE_TYPE` (only honored with `CACHESLUICE_TEST_HARNESS=1`), per-item `-BeforeItemAction` runtime process re-check for delete and compress, volume-override harness gating, and default-off GUI source checks (ToolTip reuse/disposal, CleanSelected try/finally + enableContent, info scrolling, .exe process-name consistency, scan-failure status, async exception handling, AppVersion 1.3.4). If the temp volume is not NTFS the NTFS roundtrip block prints `SKIP` and is not faked.
- `Run-ContentCnnTests.ps1` — real C# v3.1 inference against the stripped committed model: schema-3/architecture/type/no-safety-head/per-channel-int8/feature-contract/hash validation, C#↔Python parity probes from the evaluation JSON (class/fine probabilities, derived safety rule, cascade decision, class; max diff 5e-7 < 1e-5), neutral degradation (missing, corrupt, wrong schema/arch/type/shape/temperature/hash, old v2 model, injected safety-head labels, wrong feature kind), real inference on cache/user/unknown fixtures **plus v3 adversarial/edge fixtures** (keyword-adversarial cached JS/HTTP, plain user notes without keywords, CJK user text, short <4KB user and cache files, encrypted user backup), cold latency with distinct samples (avg/p95 ≤ 25 ms, cache bypassed), content-hash prediction cache, cascade support (C# implemented; feature-only deployment has cnnWeight=0/cascade disabled), **fail-closed wrapper on a locked/unreadable sampled file (neutral, never clean)**, wrapper aggregation (clean needs all clean; any block vetoes), 4 KB sampling, Discovery scan integration (default off, clean evidence, block veto downgrade, missing/corrupt model neutral, stats), content-veto enforcement on delete/compress, GUI Beta markers, locked-test acceptance (`user_data→clean = 0`, block recall ≥95%, non-block ≤15%, cache→clean ≥0.40, unknown→review ≥0.25, class ≥0.60 / safety ≥0.55, review precision ≥0.30), three-group × 3-seed evaluation report consistency (rawTemplateOverlap 0, 4 splits, two styles per split, calibration split independence, bootstrap CIs, exact McNemar, worst groups, float32 vs per-channel int8, no safety labels, logicalHash/artifactHash/env versions), doc/model/README consistency, and deterministic generator reproducibility / C#↔Python sampling parity when a numpy-capable Python is found (`CACHESLUICE_PYTHON` or `python`/`py`). No network is used.

The content-CNN suite needs no Python for its core checks; locally the generator/sampling parity checks are `SKIP` if no suitable Python is available (CI sets `CACHESLUICE_REQUIRE_PYTHON=1` so this cannot pass silently in workflows).

## Artifact smoke (`Verify-Artifacts.ps1`)

Used by all CI/release workflows after building:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Verify-Artifacts.ps1 -Version 1.3.4 [-MsixPath dist\CacheSluice-1.3.4-x64.msix]
```

Checks CLI/GUI PE `ProductName`/`ProductVersion`, prints SHA-256, starts the built CLI for a menu-exit smoke (`4`), and (when an MSIX is given) verifies the MSIX's `CacheSluice.Gui.exe` hash matches the freshly built GUI and the manifest Identity Version matches `version.json` + `.0`.

## Real-machine read-only check

Before a release, run a read-only preview against a real Windows machine:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\CacheSluice.ps1 -Profile deep -Json -ReportDir "$env:TEMP\cachesluice-check" -LogDir "$env:TEMP\cachesluice-check"
```

Expected: exit code 0, zero errors, sensible rule coverage for the apps installed on that machine, and no changes. Do not attach real reports to issues or commits.

## Executable smoke test

```powershell
# Menu: press 1 (preview), then 4 (exit) via stdin when redirected
"1`n4`n" | .\dist\CacheSluice.exe
```

For destructive tests, use the synthetic fixture with the script engine; never run apply against a real machine just to test rules.

## Signing verification (after approval)

```powershell
$sig = Get-AuthenticodeSignature .\CacheSluice-vX.Y.Z-win-x64.exe
$sig.Status                        # Valid
$sig.SignerCertificate.Subject     # SignPath Foundation
(Get-Item .\CacheSluice-vX.Y.Z-win-x64.exe).VersionInfo | Select-Object ProductName, ProductVersion
Get-FileHash .\CacheSluice-vX.Y.Z-win-x64.exe -Algorithm SHA256
```

Check the hash against the release's `SHA256SUMS.txt`.
