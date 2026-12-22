# Changelog

## 1.3.1 — 2026-12-22 (audit-fix release; GitHub pre-release published; not yet submitted to Microsoft Store)

Follow-up to the read-only 1.3.0 audit (`audit-20261222.md`). The Microsoft Store 1.3.0 submission (package 1.3.0.0) remains in certification and is not modified by this build; GitHub pre-release remains v1.3.0 until a 1.3.1 release is intentionally published.

- **Content-veto enforcement (CORE-01)**: delete and compress now re-run content analysis with the scan's setting. The GUI selection JSON carries `enableContent`; engine calls accept `-EnableContentAnalysis`. Content-analysis keys are distinct from plain keys, so a stale content-vetoed key presented without proof is rejected (`skipped-not-found`); vetoed candidates are `skipped-content-veto`, including when content changed after the scan. Content analysis remains opt-in/off by default.
- **Shared user-data protection on delete (CORE-02/CORE-06)**: the global user-data filename/extension list is now defined once in `lib/PathGuard.ps1` and enforced by both deletion (`Invoke-CacheSluiceDirContents`) and compression, covering the candidate root's own name segment too. Added `*.txt`; generic candidates now preserve `report.docx`/`notes.txt`/PDF/`*.sav`/Local Storage while still deleting plain cache files.
- **Runtime re-checks (CORE-04)**: running-process state is refreshed per item right before deleting/compressing (and per engine target); apps started during cleanup are skipped (`skipped-running`). Injectable `-BeforeItemAction` test seam covers mid-selection app start.
- **Test hooks (CORE-03)**: `CACHESLUICE_TEST_FIXED_DRIVES` and `CACHESLUICE_TEST_STEAM_LIBRARIES` now require `CACHESLUICE_TEST_HARNESS=1` like the other test overrides; documented as test seams, not a security boundary.
- **Privacy (PLAT-01/CORE-05/PLAT-03)**: removed the local maintainer username/DSH path from `ml/README.md` and the DSH-path fallback from the content test; added a repository privacy scan (no local username/DSH runtime paths); PRIVACY/README/ARCHITECTURE now state default metadata-only cleaning, opt-in local ≤4 KB sampling, persistent `%LOCALAPPDATA%\CacheSluice\compression-journal.jsonl` and its cleanup, and that reports have no host/user fields but local absolute paths may include the Windows user name.
- **CI gating (PLAT-02)**: all four workflows run all four test suites (Python 3 + numpy set up, `CACHESLUICE_PYTHON` passed, `CACHESLUICE_REQUIRE_PYTHON=1` so missing Python fails), then verify PE metadata/hash/CLI menu smoke and (for MSIX) packaged exe hash + manifest version via `tests/Verify-Artifacts.ps1` before any upload/signing/release.
- **GUI (GUI-01/02/03/05/06/07, GUI-04 partial)**: one shared row ToolTip disposed on clear/form dispose; `CleanSelected`/experiment actions wrapped in try/finally with selection write inside, `enableContent` carried, experimental toggles disabled while busy, async void handlers catch and surface errors; settings/info body scrolls (`AutoScroll` + `AutoScrollMinSize`); scan stats consistent after content veto; scan failure updates experimental status; GUI process-name lookup strips `.exe`; minimum height lowered to 600 with right-column scrolling (high-DPI scaling still needs real-machine verification).
- **Version single source (PLAT-06)**: added `version.json` (1.3.1); Engine/PathGuard/GuiHost/manifest constants bumped; build scripts default to `version.json` and reject mismatches/source drift; release workflows reject input version mismatches; README hash/version, CITATION and workflows updated. `config/app-rules.json` `minEngineVersion` remains 1.2.0 and is now enforced at rule-DB load (CORE-08).
- **Training reproducibility (PLAT-09)**: `ml/train_content_cnn.py` default epochs now 36 (matching committed model/docs); docstring and eval/ml docs commands updated; metadata consistency test added.
- **Docs (PLAT-04/05)**: README/ARCHITECTURE/CACHE_DISCOVERY/STORE/SIGNPATH_APPLICATION/LISTING/llms updated for multi-drive, 49 families/165 rules, 1.3.0 Store status (submitted 2026-12-22, awaiting certification), explicit signing matrix (SignPath = console only; Store = MSIX/GUI; GitHub GUI unsigned), and legacy 1.2.0 screenshot labeling.
- **Build/MSIX (PLAT-14)**: `msix.ps1` stages under `%TEMP%` so tracked `msix/` files stay clean.
- **Tests**: four suites 418 (+17) / 41 (+4) / 70 (+17) / 65 (+16) all pass, FAIL=0, SKIP=0; rebuilt CLI/GUI/MSIX 1.3.1 verified (`CacheSluice.Gui.exe` SHA-256 `24876c9dcd113539b6e912e4ee22474d62a29a7b242ac19cd0f4a132b3343102`, root=dist; MSIX contains the same GUI exe and manifest 1.3.1.0).
- **Not done / follow-ups**: Actions SHA pinning and release-job permission split (PLAT-07); automatic GUI/MSIX publication assets (PLAT-08); D3DSCache strong-identity signals (CORE-09 — no truthful app identity signal, remains medium/manual); high-DPI layout verification (GUI-04 — needs VM/real display); git history was rewritten and force-pushed on 2026-12-22 to remove all local-machine path strings (all branch/tag refs updated; GitHub may retain cached dangling objects by commit SHA until a GitHub Support purge); GUI real-click/VM verification of the layout changes not re-run.

## 1.3.0 — 2026-12-22

First update after the 1.2.0 Microsoft Store release; both the legacy ClearC product and CacheSluice remain published in the Microsoft Store.

- **Rules and safety**: schema v2 app rules expanded to **49 app families / 165 rules**; global protections for Steam `common`/`workshop`/`userdata`/`downloading`/`temp`; game-category grouping; multi-drive support for local fixed NTFS drives with per-drive protected roots; Steam library discovery via registry and `libraryfolders.vdf` (`%STEAMLIBRARIES%`, `%FIXEDDRIVES%`).
- **Offline cache classifier**: lightweight 14-feature logistic model (advisory only) with AI hint/reason fields in the GUI; never changes tier/deletable.
- **Experimental (Beta) features — default off**: in-process NTFS transparent compression/decompression (`FSCTL_SET_COMPRESSION`, dry-run by default, rollback, journal/undo, no external processes) and a KB-level depthwise CNN content classifier (6,774 parameters, 35,398-byte int8 model, pure C# inference). Both require explicit opt-in and risk confirmation; content analysis is advisory/veto only. Synthetic holdout: content accuracy 96.05%, safety accuracy 95.37% (known LevelDB Local Storage confusion); not a real-world precision claim.
- **Fixes**: relative-path `never` entries (e.g. `User\settings.json`) are now preserved during app-rule cleanup; all PowerShell scripts carry UTF-8 BOM for en-US Windows PowerShell 5.1; CLI `-Json` is ASCII-safe (`\uXXXX`) for legacy console code pages.
- **Verification**: host tests 401 + 37 + 53 + 49 checks; Windows 11 Enterprise Eval en-US VM run: 33 checks PASS, 0 FAIL, 0 UNKNOWN (new experimental suites 53/0/0 and 41/0/1 SKIP, GUI Beta card default-off/risk check PASS).
- Store update 2 (package 1.3.0.0) was submitted for certification on 2026-12-22 (currently 正在认证更新; Store still serves 1.2.0 until certification passes) and GitHub release v1.3.0 uses the rebuilt GUI/CLI/MSIX; Windows builds remain unsigned on GitHub (Store re-signs its package).

## 1.2.0 — 2026-12-15

Renamed the project and GUI preview from **ClearC** to **CacheSluice** to avoid confusion with an existing ClearC product. The legacy Microsoft Store submission (`ClearC` 1.0.0, Store ID `9NJPMG5780LS`) remains in certification and is not modified.

- CacheSluice GUI preview: cache discovery GUI with 35 app families / 106 rules, bounded generic medium fallback, grouped collapsible list, dark custom scrollbar, DPI-aware resizable window, scan/cleanup progress, running-item recheck, prominent selected/released size, inline cleanup results, dark info pages, rounded checkboxes, and a legal disclaimer in Settings.
- Executables and embedded resources renamed to `CacheSluice.exe` / `CacheSluice.Gui.exe`; repository renamed to `dxin404/CacheSluice-c-drive-cleaner`.
- Store documentation clarifies that the current Store product is legacy `ClearC` 1.0.0; a `CacheSluice` Store reservation/submission has not been started.

## 1.0.0 — 2026-12-15

First public release.

- Single-file Windows x64 executable with in-process PowerShell engine and JSON rules.
- Keyboard-only menu: 1 preview / 2 standard cleanup / 3 deep cleanup (sensitive opt-in) / 4 exit.
- Broad rule coverage for consumer and developer caches: browsers, GPU shader caches, development toolchains, game launchers, communication/media apps, Windows temporary and diagnostic files.
- Protected user data: chat histories, editing drafts, game saves, browser identities, Office/OneNote data, install/repair data, system recovery data.
- Run-aware and lock-aware skipping; no process termination, no automatic elevation, no external cleaner tools, no network.
- Privacy cleanup for open-source publication: no host/user fields in reports; machine-specific rules/docs removed.
- Reproducible GitHub Actions build on Windows runners; PE version resource `CacheSluice` / semantic version.
- SignPath Foundation code-signing application prepared; releases marked unsigned until a signed release is published.
