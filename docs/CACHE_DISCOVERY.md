# Software cache discovery (GUI, v1.3.4)

Status (2026-12-24): **v1.3.3** (content model v3: raw-template holdout evaluation, 1D byte+segment CNN demoted to experimental increment, feature branch deployed, fail-closed wrapper) is published as an unsigned GitHub pre-release and has not been submitted to the Store. The current source is **v1.3.4** (`fix/cnn-v3-followup`, content model v3.1: reproducible retained frozen dataset, keyword-feature ablations, feature-only fallback retained), not yet released/tagged/submitted; neither 1.3.3 nor 1.3.4 has been submitted to the Store. v1.3.2, v1.3.1 and v1.3.0 are superseded by v1.3.3. At the 2026-12-22 Partner Center check, CacheSluice 1.2.0 was live in the Microsoft Store and the 1.3.0 Store update (package 1.3.0.0: schema v2 rules, multi-drive, game protections, offline classifier, experimental Beta compression/content analysis) was **submitted for certification**. Renamed from ClearC to **CacheSluice** on 2026-12-15; the legacy ClearC 1.0.0 Store product is untouched.

## Goal

Move CacheSluice beyond a fixed list of app paths: inventory installed software, find cache candidates using a versioned rule library, show them in a dark three-column GUI, and delete only after the user explicitly allows it.

## What the prototype does

1. **Software inventory (read-only)**
   - Registry uninstall entries: HKLM 64-bit, HKLM WOW6432Node, HKCU.
   - AppX/MSIX package metadata (`Get-AppxPackage`, list only; no AppX cache rules yet).
   - Start Menu `.lnk` shortcuts (target executable only).
   - Signer metadata (`Get-AuthenticodeSignature`) is read only for executables named in the rule library.
   - Install directories are **not** searched for arbitrary executables; only rule-known exe names at the install root are checked for registry entries without an exe icon.
2. **Rule-directed cache discovery**
   - Schema-2 rule root tokens: `%LOCALAPPDATA%`, `%APPDATA%`, `%PROGRAMDATA%`, plus `%FIXEDDRIVES%` (all ready local fixed drives) and `%STEAMLIBRARIES%` (Steam libraries discovered from registry + `libraryfolders.vdf` on local fixed drives). PathGuard allows any local fixed drive, protects every drive root/system directory, and still rejects network/removable drives and reparse points.
   - App rules use schema v2 with `category`, optional `source`/`evidence`, review/expiry ordering validation, and relative-path `never` entries (for example `User\settings.json`).
   - A path pattern is expanded segment by segment; only `*` wildcards in the pattern are enumerated, with a per-rule cap (64 directories).
   - **No full-drive scan, no recursive scan of user directory roots, no project/Documents/Desktop scanning, no reparse-point traversal.**
   - Each candidate directory is checked against `PathGuard` and existing protected paths.
   - **Generic fallback (medium only)**: bounded BFS (max depth 3, 2 s budget, 60 candidates) under `%LOCALAPPDATA%`, `%APPDATA%`, `%PROGRAMDATA%` for cache-like directory names (`Cache`, `Code Cache`, `GPUCache`, `DawnCache`, `ShaderCache`, `GrShaderCache`, `CacheStorage`, `Crashpad`, `Media Cache`, `webcache`, `cache2`). It skips `Microsoft`, `Packages`, `Programs`, `Temp`, reparse points and protected paths. Generic candidates are always medium and never default-selected; a global never-list (Cookies/Login Data/History/Local Storage/IndexedDB/etc.) applies.
3. **Confidence**
   - **High**: strong app identity + reviewed exact rule + rule not expired + markers (direct, or one/two levels nested for Chromium-style `Cache_Data`/`js` layouts) + safe path. A running app keeps its high tier but is shown with a disabled checkbox (`Deletable=false`) and is skipped by cleanup. Rule `ceiling` no longer lowers a strong-identity item; it remains advisory metadata. High items are selected by default, but still require a confirmation dialog before deletion.
   - **Medium**: weak identity, no installed-app match (leftover cache), missing structure marker, expired rule, or generic fallback. Medium is optional and unchecked by default. Running medium items are disabled.
   - **Low**: unknown apps with no rule and no generic cache-name match, self-written/portable/nonstandard apps. Not shown and not prompted; only counted in the summary.
4. **Deletion**
   - The GUI sends candidate keys plus `enableContent` (the content-recognition state used for the scan). The backend re-runs discovery with the **same** content-analysis setting, verifies the key/tier/safety/running state and re-checks the path before deleting. A content-analysis key without `enableContent` proof is rejected as `skipped-not-found`; content-vetoed candidates are `skipped-content-veto`.
   - The process snapshot is refreshed per candidate right before deletion; an app started after the scan causes `skipped-running`. The same per-item refresh applies to compression.
   - Deletion uses `Invoke-CacheSluiceDirContents` with each rule's `never` list **and** the shared global user-data policy (from `lib/PathGuard.ps1`, also used by compression): `Cookies`, `Login Data`, `Login Data For Account`, `History`, `Bookmarks`, `Web Data`, `Local State`, `Preferences`, `Local Storage`, `IndexedDB`, `Session Storage`, `Saved Games`, `*.sav`, `*.docx`, `*.xlsx`, `*.pptx`, `*.pdf`, `*.txt`, `*.kdbx`, `*.pst`, `*.ost`; the candidate root's own name segment is checked too.
   - No automatic deletion. No admin elevation; no process termination.
   - The experimental content recognition (Beta) is off by default; when enabled it locally samples ≤4 KB/file (≤12 files/candidate), is advisory/veto-only, and is re-evaluated on the destructive rescan when `enableContent=true`.

## Current rule library

`config/app-rules.json` — schemaVersion 2, dbVersion `2026.12.18.1`, published 2026-12-18, `minEngineVersion` 1.2.0 (checked against the engine version at load; a newer-required rule DB is rejected).

- **49 app families / 165 cache rules**:
  - browsers/email: Chrome, Edge, Brave, Vivaldi, Opera, Firefox, Thunderbird;
  - communication/collaboration: Discord, Slack, Teams classic, Zoom, Notion, Obsidian, Postman, and curated Electron apps (Cursor, VSCodium, Signal, Figma, GitHub Desktop, ClickUp, Linear, Trello, Mattermost, Element, Bitwarden);
  - development: VS Code, npm, pip, NuGet, Yarn, pnpm, Go build, JetBrains, Composer;
  - games/game launchers: Steam, Epic, Battle.net, Ubisoft, Riot Client, GOG GALAXY, EA app (category `game`);
  - GPU/system: NVIDIA, AMD, Intel, D3DSCache (D3DSCache has no app identity signals, so it remains medium/manual only);
  - media: CapCut, Jianying, Spotify, Adobe Acrobat.
- Long-tail families carry `ceiling: "medium"` as advisory metadata only; it does not downgrade a strong-identity item. High requires strong app identity, a reviewed path, required markers, not expired, and a safe path. (Running high items stay high but disabled.)
- Each rule carries `root`, `path`, `markers`, `never`, `ceiling`, `reviewedAt`, `expiresAt`.
- **All seed rules are schema-validated and fixture-tested, not proven on every app/version.** Real-machine spot checks on this development machine found pip, Steam, Edge, NVIDIA, D3DSCache, AMD, Jianying and others; other rules must be validated before relying on them. High-confidence items always require user confirmation.

## GUI

Built as a separate WinForms executable; the Store MSIX packages this GUI executable (`CacheSluice.Gui.exe`), while the legacy console build remains separate:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build-gui.ps1 -Version 1.3.1
# dist\CacheSluice.Gui.exe (also copied to the repo root for the current version.json default build)
```

Layout follows the requested Steamcommunity 302 reference: dark maroon theme, custom title bar, left sidebar (logo, app name, navigation), middle grouped cache cards with checkbox rows and tier badges, right control/summary cards plus the experimental (Beta) card. The GUI is DPI-aware (`PerMonitorV2` manifest) with fixed-pixel layout, defaults to ~1120x720 physical, and is resizable by dragging any window edge/corner (minimum 1000x600, custom title bar; the right column and settings/info body scroll when needed); fonts are rendered by GDI/clear-type rather than bitmap-scaled. High-DPI (125%/150%) layout still needs real-machine/VM verification.

Other 2026-12-15 polish:
- 规则库 / 清理日志 / 设置 now open as dark in-window pages in the middle/right area (same card style as cache scan), keeping the sidebar visible; they no longer use white MessageBox dialogs.
- Checkboxes are custom rounded controls: checked state is a white rounded box with a black tick; indeterminate is white with a black dash; unchecked is a dark rounded outline.
- The bottom-right “安全边界” card was removed as requested.
- Resizing uses a border hit-test filter so all edges/corners work even over child controls; the list, info cards and scrollbar reflow. During a user drag the heavy cache list is hidden behind a lightweight “正在调整窗口大小…” placeholder; layout and scrollbar are recomputed once on mouse release, avoiding per-pixel relayout/repaint stutter.
- Scanning shows an animated indeterminate progress bar with elapsed seconds and status text in the middle column (the backend scan is a single runspace call, so true per-stage percentages are not available).
- Running items remain unchecked and non-deletable after a scan. Their row checkbox is clickable: clicking it re-checks process state in-process; if the app is still running the box stays unchecked and a hint is shown; once closed, the click enables and checks the item (and decrements the running count). Deletion still re-scans and rejects keys whose app is running again.
- The 清理控制 card shows the selected size as a large value (e.g. `213.8 MB`) with “已选 N 项” above it; after cleanup it switches to “本次清理释放 N B” in green. Cleanup results are no longer a MessageBox: the result and error summary appear inline in the card, with full notes in 清理日志. If nothing was deleted, the card says why (occupied/permission/missing).
- Cleanup uses the same progress overlay as scanning (`正在清理所选缓存` + indeterminate bar + elapsed time). The elapsed timer uses a `Stopwatch` (not a 250 ms tick counter), so it reports real seconds.
- 设置 includes a 4-clause 免责声明 (as-is, no warranty, user assumes risk, limitation of liability, not professional advice; rights under applicable law preserved).

List behavior:
- Groups with high-confidence items are expanded by default; other rule groups are collapsed. Generic candidates are aggregated into one collapsed “通用匹配（中置信度）” group at the end.
- Click an app name / 收起 / 展开 to toggle one group; use “全部折叠 / 全部展开” to switch the whole list. Collapsed groups keep their selection state.
- The middle list uses a custom dark scrollbar (not the white native scrollbar); mouse wheel and thumb dragging work. The window is not topmost by default.
- Header count shows high / medium groups; footer shows ignored low-confidence count and generic count.

Current limitations:

- No online rule-library update yet; updates, signatures and rollback are designed but not implemented. The GUI is offline and makes no network calls.
- No AppX cache rules yet; D3DSCache remains medium/manual because it has no app identity signals.
- Only high/medium indexed rules; `低` is a count only.
- The last cleanup summary is kept in memory for the current run only; the experimental compression journal persists at `%LOCALAPPDATA%\CacheSluice\compression-journal.jsonl`.
- GitHub GUI/MSIX builds are unsigned (Microsoft Store re-signs its MSIX; SignPath, when approved, covers only the console `CacheSluice.exe`).
- Launching a locally built unsigned exe may show Windows' “打开文件 - 安全警告”; this is the same unsigned-binary issue as the existing portable release.
- Experimental Beta features (content recognition, NTFS compression) are off by default and carry misjudgement/compatibility risk; the content model is trained on synthetic data only and is not a real-world accuracy claim.

## Verification

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-AllTests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build-gui.ps1 -Version 1.3.1
```

Discovery tests use a synthetic fixture under `%TEMP%`; they never touch real user caches. They cover high/medium/low tiers, markers, expiry, running apps, never-list preservation (including relative-path entries), the shared global user-data deletion policy (docx/txt/pdf/sav/Local Storage), Chromium Local State traversal rejection, explicit selection deletion, seed rule DB size (locked to 49 families / 165 rules) and schema v2, `minEngineVersion` rejection, generic fallback, multi-drive Steam library discovery/game-data protection, and classifier safety hints. The four suites' counts are recorded in [TESTING.md](TESTING.md); content-veto delete/compress enforcement lives in `Run-ContentCnnTests.ps1`.

## Next steps

1. Add more app families with fixtures and verify against real installs.
2. Implement signed rule-library updates (default on with clear notice + opt-out), per-rule expiry downgrade, rollback and schema validation; no user data upload.
3. Add a locale/Chinese-aware rule field and Store listing updates for the new version (Store 1.3.0 is in certification; do not swap the in-flight package).
4. After Store certification of 1.3.0, submit the next validated build through the Store; SignPath, if approved, covers only the console exe.
