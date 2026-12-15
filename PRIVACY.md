# Privacy Policy

CacheSluice is a local, offline Windows cache-cleaning utility. **It does not collect, store, transmit, or sell personal data.**

## What CacheSluice does not do

- No telemetry, analytics, crash reporting, update checks, accounts, or advertising.
- No network connections of any kind.
- No third-party bundles, offers, or downloads.
- No reading of file contents for transmission; cleaning works on file metadata and paths.
- Reports do not include the computer name or user name. They contain local paths chosen by the running profile only so the user can review what was scanned; reports are written only where the user (or the host's temporary working directory) requests.

> This program will not transfer any information to other networked systems unless specifically requested by the user or the person installing or operating it.

## Data written locally

When run through the signed single-file executable, the host unpacks its embedded rules/scripts into a temporary working directory and removes that directory on exit. Scan reports and logs stay in that temporary directory and are deleted with it. When the PowerShell script (`CacheSluice.ps1`) is used directly, reports and logs are written to the paths chosen with `-ReportDir` / `-LogDir` (or the project defaults) and remain on the local machine until the user deletes them. They never leave the machine.

## Third parties

The only external service involved in distributing CacheSluice is GitHub (source and releases) and SignPath.io / SignPath Foundation (code signing). CacheSluice itself does not contact either service at runtime.

## Contact

Open an issue or a private security report in the repository: <https://github.com/dxin404/CacheSluice-c-drive-cleaner>.
