# Microsoft Store listing — CacheSluice (new product)

> **New product, not an update to legacy ClearC.** The legacy Store product `ClearC` 1.0.0 (Store ID `9NJPMG5780LS`, identity `isana.ClearC`) is live and must not be touched. This listing is for the **CacheSluice** product (Store ID **`9N04NXJY3W`**, identity `isana.CacheSluice`) created in Partner Center on 2026-12-15. Submission 1 (1.2.0.0) is **in the Microsoft Store**: <https://apps.microsoft.com/detail/9N04NXJY3W>. Submission 2 (1.3.0.0) carries the schema v2 rules, multi-drive support, game protections, offline classifier and experimental Beta compression/content analysis; it was **submitted for certification on 2026-12-22** and is awaiting certification/publication (not yet confirmed).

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
| Version | 1.3.0.0 |
| MSIX | `dist/CacheSluice-1.3.0-x64.msix` (unsigned; Store re-signs) |
| Package executable | `CacheSluice.Gui.exe` (GUI preview, no console window) |
| Category | Utilities |
| Pricing | Free |
| Age rating | Everyone / 3+ (no user-generated content, no ads, no purchases) |

## Listing text (English)

**Name:** CacheSluice — C Drive Cache Cleaner

**Short description (≤ 270 chars):** Free up C drive space safely. CacheSluice finds regenerable caches of installed Windows apps, shows high/medium confidence candidates, and deletes only what you confirm. No full-disk scan, no telemetry, never touches chats, drafts, saves or logins.

**Description:**

CacheSluice is a free, open-source C drive cache cleaner for Windows 10/11. It helps you reclaim space taken by regenerable application caches — browser caches, Electron and communication apps, GPU shader caches, game launchers, developer package managers and media tools — without wiping user data.

How it works:
1. Inventories installed software from the registry, Start Menu shortcuts and AppX metadata (read-only).
2. Matches 35 app families / 106 reviewed cache rules and a bounded generic fallback (cache-like names only; max depth 3, 2 seconds, 60 candidates).
3. Grades candidates:
   - High: strong app identity, reviewed and unexpired rule, required markers present, safe path. Selected by default, but still requires your confirmation.
   - Medium: weak identity, missing marker, generic fallback or unmatched leftover. Optional and unchecked.
   - Low: counted only, never shown or suggested for deletion.
4. Confirms with you, then re-scans and re-validates before deleting. Running applications are never terminated; their rows can be re-checked by clicking the checkbox after you close the app.

Safety:
- C: drive only; searches only %LOCALAPPDATA%, %APPDATA% and %PROGRAMDATA%; no full-disk scan and no recursion through junctions/reparse points.
- Never-lists protect browser cookies, passwords, history, bookmarks, local storage and IndexedDB; chat records; editing drafts/projects; game saves; Office/OneNote documents; installer/repair data; and system files.
- No registry cleaning, no background service, no admin elevation, no external cleaner processes.
- No telemetry, no network requests, no account.

Interface:
- Dark three-column WinForms UI with groups you can collapse/expand.
- DPI-aware, resizable window; custom dark scrollbar.
- Prominent selected item count and total size; scan and cleanup progress with real elapsed time.
- Inline cleanup result and a local cleanup log; legal disclaimer in Settings.

Current package: GUI v1.3.0 (Windows 10/11 x64). Application caches are rebuilt by the apps. Deletion is irreversible; nothing is deleted until you confirm. Rules are local/bundled; online rule updates are not implemented yet.

**Features (short bullets):**
- Safe C drive cache cleanup with explicit confirmation
- Registry/Start Menu/AppX software inventory + 35 app families / 106 cache rules
- High/medium confidence model and never-lists for user data
- Running-app detection with local re-check
- No full-disk scan, no telemetry, no network

**Privacy policy:** https://github.com/dxin404/CacheSluice-c-drive-cleaner/blob/main/PRIVACY.md
**Support:** https://github.com/dxin404/CacheSluice-c-drive-cleaner/issues
**Source:** https://github.com/dxin404/CacheSluice-c-drive-cleaner

## Screenshots

- `store/screenshots/02-gui-cache-scan-1920x1080.png` — sanitized GUI screenshot using demo cache paths (`C:\ProgramData\CacheSluiceDemo\...`) and no user name or personal path. Use this for the new product; do **not** upload the legacy ClearC console screenshot `01-main-menu-1920x1080.png`.

## Restricted capability justification (runFullTrust)

Paste when Partner Center asks for the runFullTrust justification:

"CacheSluice is a local C drive cache cleanup utility. It must read installed-app registry entries and cache directories under the user's AppData/ProgramData folders, check running processes by name to avoid deleting in-use files, and delete only user-selected cache files. No network, no telemetry, no background service, no admin elevation. Full trust is required for local filesystem enumeration/deletion and in-process PowerShell engine hosting (no child processes)."

(Character count: ~460; shorten if the field has a lower limit.)

## Submission checklist (new product)

- [x] Create new product in Partner Center (Apps and games → New product → MSIX or PWA app), reserve **CacheSluice**, record Store ID `9N04NXJY3W` and identity `isana.CacheSluice`.
- [x] Confirm `msix/Package.appxmanifest` identity/publisher/version = Partner Center values (`isana.CacheSluice`, 1.2.0.0).
- [x] Upload `CacheSluice-1.2.0-x64.msix`; package validated (runFullTrust warning only).
- [x] Pricing free; global markets; category Utilities & tools → File manager.
- [x] Listing: English name, short description, description, features, screenshot `02-gui-cache-scan-1920x1080.png`, copyright, developer; section complete.
- [x] Age rating questionnaire; section complete.
- [x] `runFullTrust` justification (473 characters).
- [x] Save each section and reopen to confirm; **submitted for certification 2026-12-15**.
- [x] After submission record Store ID/status; did not modify legacy ClearC 1.0.0.
- [ ] Wait for certification result; if approved, add the Store link to README; if rejected, fix and resubmit. Do not claim publication before the Store page is live.
