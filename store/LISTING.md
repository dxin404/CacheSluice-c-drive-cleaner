# Microsoft Store listing — CacheSluice (new product)

> **New product, not an update to legacy ClearC.** The legacy Store product `ClearC` 1.0.0 (Store ID `9NJPMG5780LS`, identity `isana.ClearC`) is live and must not be touched. This listing is for the **CacheSluice** product (Store ID **`9N04NXJY3W`**, identity `isana.CacheSluice`) created in Partner Center on 2026-12-15. Submission 1 (1.2.0.0) is **in the Microsoft Store**: <https://apps.microsoft.com/detail/9N04NXJY3W>. Submission 2 (1.3.0.0) carries the schema v2 rules, multi-drive support, game protections, offline classifier and experimental Beta compression/content analysis; it was **submitted for certification on 2026-12-22** and is **awaiting certification/publication** (not yet confirmed).
>
> **Repository vs Store version:** repository source is now **1.3.1** (audit-fix branch; not submitted/tagged/released). The package in Store submission 2 remains **1.3.0.0** and must not be replaced while certification is in progress. Text below describes the 1.3.0/1.3.1 product (49 families / 165 rules, local fixed drives); the earlier 1.2.0 listing text is retained in the 1.2.0 submission only.

## Identity

| Field | Value |
|---|---|
| Product | CacheSluice (new Microsoft Store product) |
| Store ID | `9N04NXJY3W` |
| Product URL | `https://apps.microsoft.com/detail/9N04NXJY3W` |
| Legacy product (untouched) | ClearC 1.0.0, Store ID `9NJPMG5780LS`, identity `isana.ClearC` |
| Package/Identity/Name | `isana.CacheSluice` (confirmed from Partner Center product identity page) |
| Publisher | `CN=16CBEB3E-CA4A-4125-AB75-6AA1686BEC7D` |
| Publisher display name | `isana` |
| Version | 1.3.0.0 (Store submission 2, in certification); repository source 1.3.1 (not submitted) |
| MSIX | `dist/CacheSluice-1.3.0-x64.msix` (submission 2, unsigned; Store re-signs) |
| Package executable | `CacheSluice.Gui.exe` (GUI preview, no console window) |
| Category | Utilities |
| Pricing | Free |
| Age rating | Everyone / 3+ (no user-generated content, no ads, no purchases) |

## Listing text (English)

**Name:** CacheSluice — C Drive Cache Cleaner

**Short description (≤ 270 chars):** Free up disk space safely. CacheSluice finds regenerable caches of installed Windows apps, shows high/medium confidence candidates, and deletes only what you confirm. No full-disk scan, no telemetry, never touches chats, drafts, saves or logins.

**Description:**

CacheSluice is a free, open-source Windows cache cleaner for Windows 10/11. It helps you reclaim space taken by regenerable application caches — browser caches, Electron and communication apps, GPU shader caches, game launchers, developer package managers and media tools — without wiping user data. It works on all ready local fixed drives (C:, D:, ...) and follows Steam library roots.

How it works:
1. Inventories installed software from the registry, Start Menu shortcuts and AppX metadata (read-only).
2. Matches **49 app families / 165 reviewed cache rules** (schema v2) and a bounded generic fallback (cache-like names only; max depth 3, 2 seconds, 60 candidates).
3. Grades candidates:
   - High: strong app identity, reviewed and unexpired rule, required markers present, safe path. Selected by default, but still requires your confirmation.
   - Medium: weak identity, missing marker, generic fallback or unmatched leftover. Optional and unchecked.
   - Low: counted only, never shown or suggested for deletion.
4. Confirms with you, then re-scans and re-validates before deleting. Running applications are never terminated and are skipped (including apps started during cleanup); running rows can be re-checked by clicking the checkbox after you close the app.

Safety:
- Local fixed drives only (network/removable drives rejected); searches reviewed rule roots under %LOCALAPPDATA%, %APPDATA%, %PROGRAMDATA% and Steam library roots; no full-disk scan and no recursion through junctions/reparse points.
- Never-lists plus a shared global user-data policy (deletion and compression) protect browser cookies, passwords, history, bookmarks, local storage and IndexedDB; chat records; editing drafts/projects; game saves; Office/text/PDF files; installer/repair data; and system files.
- No registry cleaning, no background service, no admin elevation, no external cleaner processes.
- No telemetry, no network requests, no account. Experimental Beta features (NTFS compression and content recognition) are off by default, require explicit opt-in, and content recognition only reads at most 4 KB per sampled file locally (never uploaded).

Interface:
- Dark three-column WinForms UI with groups you can collapse/expand.
- DPI-aware, resizable window; custom dark scrollbar; settings/legal text scrolls at smaller window sizes.
- Prominent selected item count and total size; scan and cleanup progress with real elapsed time.
- Inline cleanup result and a local cleanup log; legal disclaimer in Settings; experimental Beta card with two default-off toggles.

Current package: GUI v1.3.0 (submission 2, in certification; Windows 10/11 x64). Application caches are rebuilt by the apps. Deletion is irreversible; nothing is deleted until you confirm. Rules are local/bundled; online rule updates are not implemented yet.

**Features (short bullets):**
- Safe cache cleanup with explicit confirmation
- Registry/Start Menu/AppX software inventory + 49 app families / 165 cache rules
- High/medium confidence model, never-lists and shared user-data file protection
- Local fixed-drive and Steam-library support
- Running-app detection with local and per-item backend re-checks
- No full-disk scan, no telemetry, no network

**Privacy policy:** https://github.com/dxin404/CacheSluice-c-drive-cleaner/blob/main/PRIVACY.md
**Support:** https://github.com/dxin404/CacheSluice-c-drive-cleaner/issues
**Source:** https://github.com/dxin404/CacheSluice-c-drive-cleaner

## Screenshots

- `store/screenshots/02-gui-cache-scan-1920x1080.png` — **legacy 1.2.0 screenshot**: sanitized GUI screenshot using demo cache paths (`C:\ProgramData\CacheSluiceDemo\...`) and no user name or personal path, but it displays `CacheSluice 1.2.0` and has no experimental Beta card. It is kept as the historical asset used for earlier submissions; do **not** present it as a 1.3.x screenshot. Re-capture a 1.3.1+ GUI screenshot (with the Beta card and 49/165 rule library) before the next Store submission after 1.3.0 certification completes. Do **not** upload the legacy ClearC console screenshot `01-main-menu-1920x1080.png`.

## Restricted capability justification (runFullTrust)

Paste when Partner Center asks for the runFullTrust justification:

"CacheSluice is a local C drive cache cleanup utility. It must read installed-app registry entries and cache directories under the user's AppData/ProgramData folders, check running processes by name to avoid deleting in-use files, and delete only user-selected cache files. No network, no telemetry, no background service, no admin elevation. Full trust is required for local filesystem enumeration/deletion and in-process PowerShell engine hosting (no child processes)."

(Character count: ~460; shorten if the field has a lower limit.)

## Submission checklist (new product)

Submission 1 (1.2.0.0, historical):
- [x] Create new product in Partner Center (Apps and games → New product → MSIX or PWA app), reserve **CacheSluice**, record Store ID `9N04NXJY3W` and identity `isana.CacheSluice`.
- [x] Confirm `msix/Package.appxmanifest` identity/publisher/version = Partner Center values (`isana.CacheSluice`, 1.2.0.0).
- [x] Upload `CacheSluice-1.2.0-x64.msix`; package validated (runFullTrust warning only).
- [x] Pricing free; global markets; category Utilities & tools → File manager.
- [x] Listing: English name, short description, description, features, screenshot `02-gui-cache-scan-1920x1080.png` (1.2.0 screenshot), copyright, developer; section complete.
- [x] Age rating questionnaire; section complete.
- [x] `runFullTrust` justification (473 characters).
- [x] Save each section and reopen to confirm; **submitted for certification 2026-12-15**; approved and published (Store shows 1.2.0; live at <https://apps.microsoft.com/detail/9N04NXJY3W>).
- [x] After submission record Store ID/status; did not modify legacy ClearC 1.0.0.

Submission 2 (1.3.0.0, in certification):
- [x] Upload `CacheSluice-1.3.0-x64.msix` (version 1.3.0.0, 49/165 rules, multi-drive, Beta features); **submitted for certification 2026-12-22**.
- [ ] Wait for certification result. Do not replace the in-flight package while certification is running. Do not claim 1.3.0 approval/publication before the Store page shows it.
- [ ] After 1.3.0 certification completes, prepare the next submission from the repository 1.3.1 audit-fix build with a refreshed 1.3.1 screenshot (current screenshot is 1.2.0), updated listing text, and a new MSIX; Store still serves the last approved package until then.
