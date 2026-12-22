# Privacy Policy

CacheSluice is a local, offline Windows cache-cleaning utility. **It does not collect, store, transmit, or sell personal data.**

## What CacheSluice does not do

- No telemetry, analytics, crash reporting, update checks, accounts, or advertising.
- No network connections of any kind.
- No third-party bundles, offers, or downloads.
- **Default cleaning only uses file metadata and paths.** When the experimental (Beta) content recognition toggle is explicitly enabled by the user, CacheSluice locally reads at most 4 KB per sampled file (up to 12 files per cache candidate) to compute an advisory content label. Those samples are processed in-process, are never uploaded, and are never written to reports or logs.
- **No separate host/user fields in reports.** Reports, audit output, manifests and guidance notes do not have `host`/`user` fields and do not record the Windows user name as a field. However, their local absolute paths (and manifest paths) can include the Windows user name or profile path; review or sanitize reports before sharing them.

> This program will not transfer any information to other networked systems unless specifically requested by the user or the person installing or operating it.

## Data written locally

- When run through the single-file executable, the host unpacks its embedded rules/scripts into a temporary working directory and removes that directory on exit. Scan reports and logs stay in that temporary directory and are deleted with it.
- When the PowerShell script (`CacheSluice.ps1`) is used directly, reports and logs are written to the paths chosen with `-ReportDir` / `-LogDir` (or the project defaults) and remain on the local machine until the user deletes them. They never leave the machine.
- **Experimental dynamic compression journal:** if the Beta dynamic compression feature is enabled and a compression/decompression action is applied, the engine appends per-file entries (local file path, candidate path, app name, sizes, UTC time) to `%LOCALAPPDATA%\CacheSluice\compression-journal.jsonl` so that it can be undone. This journal persists across runs; delete that file (or the `%LOCALAPPDATA%\CacheSluice` folder) to remove the history. It contains local paths and is not uploaded.
- The GUI's last cleanup summary stays in memory for the current run only and is not written to disk.

## Third parties

The only external services involved in distributing CacheSluice are GitHub (source and releases), Microsoft Store (Store distribution / MSIX signing) and SignPath.io / SignPath Foundation (code signing of the console `CacheSluice.exe` when approved). CacheSluice itself does not contact any of these services at runtime.

## Contact

Open an issue or a private security report in the repository: <https://github.com/dxin404/CacheSluice-c-drive-cleaner>.
