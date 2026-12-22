# Testing

## Synthetic test suite

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
```

The suite creates a disposable fixture under `%TEMP%` and redirects `LOCALAPPDATA`, `APPDATA`, `PROGRAMDATA`, `WINDIR`, `USERPROFILE` and a synthetic `CROOT` to it. It never scans or deletes real caches.

Coverage includes:

- read-only preview makes no changes; Standard/Deep separation; sensitive rules skipped by `-Yes` unless explicitly included;
- protected workspaces and saves (chat data, editing drafts, game saves, browser identity, Service Worker `Database`, IndexedDB, cookies);
- reparse-point/junction escape, read-only files, locked files, >260-character paths;
- age thresholds and active-temp skipping; pending reboot/admin/process guards;
- audit read-only behavior; include/exclude validation; recycle-bin parameter gating;
- idempotent re-runs; manifest CSV output; report privacy (no `host`/`user`);
- static scan: no external process APIs or cleaner tools in the shipped scripts;
- generic rules: browser caches, Firefox, VS Code family, teams/telegram/dingtalk, game launchers, updater installers, tokens such as `%PROGRAMFILES%`.

The test output is git-ignored (`build/test-output.txt`) and is also produced in CI.

## Discovery, experimental compression and content-CNN suites

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-DiscoveryTests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-CompressionTests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-ContentCnnTests.ps1
```

- `Run-DiscoveryTests.ps1` — synthetic cache-rule discovery, multi-drive/Steam, classifier and never/relative-path fixtures.
- `Run-CompressionTests.ps1` — experimental NTFS transparent compression: real compress/decompress roundtrip on a fixed NTFS temp fixture, measured savings, rollback when gain ≤ threshold, journal undo, never/protected/user-data exclusion, locked file (`ERROR_SHARING_VIOLATION`), sparse file, junction escape, EFS skip path (not exercised at runtime because creating an EFS file requires a certificate; the guard is implemented in `NtfsCompression.SetCompression`), simulated non-NTFS/non-fixed volume rejection via `CACHESLUICE_TEST_VOLUME_FS`/`CACHESLUICE_TEST_DRIVE_TYPE` (only honored with `CACHESLUICE_TEST_HARNESS=1`), and default-off GUI source checks. If the temp volume is not NTFS the NTFS roundtrip block prints `SKIP` and is not faked.
- `Run-ContentCnnTests.ps1` — real C# inference against the committed model: model schema/size, Python↔C# parity probes, cache/user/unknown fixtures, missing/corrupt/incompatible-model neutral degradation, wrapper aggregation, 4 KB sampling, latency, Discovery scan integration (fields/ veto-only downgrade/neutral default), and (when a numpy-capable Python is found via `CACHESLUICE_PYTHON`, the bundled DSH Python path or `python` on PATH) deterministic generator reproducibility and C#↔Python sampling parity. No network is used.

The content-CNN suite needs no Python for its core checks; the generator/sampling parity checks are reported as `SKIP` if no suitable Python is available.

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
