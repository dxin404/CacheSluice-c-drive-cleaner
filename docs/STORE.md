# Microsoft Store MSIX distribution

> **Status notice (updated 2026-12-22):** Both Store products are now **in the Microsoft Store**: legacy **`ClearC` 1.0.0** (Store ID `9NJPMG5780LS`) and the new **CacheSluice** product (Store ID `9N04NXJY3W`, <https://apps.microsoft.com/detail/9N04NXJY3W>). The repository was renamed from ClearC to CacheSluice; the new product uses identity `isana.CacheSluice`. Do not upload new packages to the legacy product. Submission 2 (package **1.3.0.0**, schema v2 rules expansion, multi-drive, game protections, offline classifier, experimental Beta compression/content analysis, encoding fixes) was **submitted for certification on 2026-12-22 and is awaiting certification** (Partner Center shows 正在认证更新); the Store currently serves 1.2.0 until certification passes and publishes automatically. No approval of 1.3.0 is claimed yet.
>
> **Repository build vs Store:** the repository source is **1.3.4** (`fix/cnn-v3-followup`, content model v3.1 — reproducible retained frozen dataset, keyword-feature ablation study, feature-only fallback retained; fix branch not yet released/tagged/submitted), while the latest published unsigned GitHub pre-release is **v1.3.3** (content model v3). Neither 1.3.2, 1.3.3 nor 1.3.4 has been built into the Store or submitted to the Store. The in-flight 1.3.0 Store submission/package was not modified; do not replace an in-flight 1.3.0 submission/package while certification is running.

CacheSluice can be distributed through the Microsoft Store as an MSIX package. This is the **zero-cost, zero-SmartScreen** route for Store installs: Microsoft Store re-signs the package and hosts it; no code-signing certificate is required for submission, and personal developer registration is free.

## Why this route

- Windows SmartScreen / Smart App Control treat Store-installed MSIX packages as trusted; the Store signature covers the package (including the embedded `CacheSluice.Gui.exe`).
- No SignPath Foundation reputation gate; no commercial certificate purchase.
- Distribution, updates, and uninstall are handled by the Store.

Trade-offs:

- The app is no longer a portable single exe; it is installed from the Store (Start menu entry, Store updates).
- Store certification is a review process; a disk-cache cleaner, full-trust capability, and console UI can receive extra scrutiny. Approval is not guaranteed.
- Store apps cannot auto-elevate; administrator-only cleanup rules are skipped.
- The portable `CacheSluice.exe` release remains separate and unsigned unless later signed via SignPath/Certum/OV.

## Technical state

- Package source: `msix/` (`Package.appxmanifest` + generated assets; staged exes are git-ignored and `msix.ps1` now stages under `%TEMP%` so the tracked folder stays clean).
- Package executable: `CacheSluice.Gui.exe` (WinForms GUI, no console window); version is driven by `version.json` (currently 1.3.4 in the repository; the in-flight Store submission is 1.3.0.0).
- Build: `build/build-gui.ps1` then `build/msix.ps1` (both validate `-Version` against `version.json`; the manifest Identity Version is checked against it too). Output e.g. `dist/CacheSluice-<version>-x64.msix`.
- Package: `runFullTrust` restricted capability; `Windows.FullTrustApplication`; Start menu entry.
- Package identity/Publisher in the manifest are the assigned Partner Center values (`isana.CacheSluice`, `CN=16CBEB3E-CA4A-4125-AB75-6AA1686BEC7D`).
- CI: `.github/workflows/msix.yml` runs all four test suites (including content CNN with Python/numpy), builds the GUI + unsigned MSIX, verifies PE metadata, hashes, CLI menu smoke and MSIX contents, and fails before upload on any failure. The Store signs the uploaded package.
- Local sideload testing requires a trusted development certificate (admin) and is optional; Store certification itself installs the Store-signed package.

## Signing scope matrix

| Artifact | Signed by | Status |
|---|---|---|
| Store MSIX (`CacheSluice.Gui.exe`) | Microsoft Store (on upload/acceptance) | 1.3.0.0 submitted 2026-12-22, awaiting certification |
| GitHub GUI `CacheSluice.Gui.exe` (root / pre-release) | — | Unsigned |
| Console `CacheSluice.exe` (GitHub release asset) | SignPath Foundation (if approved) | Application submitted 2026-12-22, awaiting review; currently unsigned |
| SignPath artifact configuration | — | Console `CacheSluice.exe` only (`.signpath/artifact-configuration.xml`); GUI/MSIX are out of scope |

## Partner Center steps (maintainer)

1. Sign in at <https://partner.microsoft.com> / <https://storedeveloper.microsoft.com>; individual account and identity verification are complete.
2. **Apps and games → New product → App**; reserve the app name (`CacheSluice` preferred; fallback `CacheSluice Cache Cleaner`).
3. Open the product → **Product management → Product identity**; copy:
   - Package/Identity/Name
   - Publisher (e.g. `CN=...`)
   - Publisher display name
   - Store ID
4. Update `msix/Package.appxmanifest` (`Identity Name`, `Publisher`, `PublisherDisplayName`, `DisplayName`) and rebuild the MSIX.
5. Start a submission; upload the MSIX; fill listing (`store/LISTING.md`), privacy/support URLs, screenshots, age rating, `runFullTrust` justification, and tester notes.
6. Submit and wait for certification. If certification requests a windowed UI or other changes, iterate.
7. After publication: add the Store link to README; keep the unsigned portable release clearly separate.

## Current status

- **Legacy product ClearC 1.0.0 (Store ID `9NJPMG5780LS`)** was submitted on 2026-12-15 and is now shown by Partner Center as **在 Microsoft Store 中** (confirmed 2026-12-22). This submission is left untouched by the CacheSluice rename.
- **New CacheSluice product** (Store ID `9N04NXJY3W`, <https://apps.microsoft.com/detail/9N04NXJY3W>) is now shown by Partner Center as **在 Microsoft Store 中** (confirmed 2026-12-22). The Store package currently served corresponds to the approved 1.2.0 submission. **Submission 2 (package 1.3.0.0)** carrying schema v2 rules expansion, multi-drive, game protections, offline classifier and experimental Beta compression/content analysis was **submitted for certification on 2026-12-22** and is awaiting certification/publication; no approval is claimed.
- Status timeline shown: submission accepted; pre-processing and certification in progress; Partner Center says certification usually takes hours, up to 3 business days.
- Partner Center individual account registered and verified by the maintainer.
- **New product `CacheSluice` created in Partner Center on 2026-12-15**: Store ID **`9N04NXJY3W`**; product identity `isana.CacheSluice`, publisher `CN=16CBEB3E-CA4A-4125-AB75-6AA1686BEC7D`, publisher display name `isana`; product URL <https://apps.microsoft.com/detail/9N04NXJY3W> (live since 1.2.0).
- `msix/Package.appxmanifest` uses `isana.CacheSluice` / `DisplayName CacheSluice` and executable `CacheSluice.Gui.exe`, version `1.3.0.0` (Store submission 2) / repository `1.3.4.0` (GitHub pre-release v1.3.3; 1.3.4 in development); assets generated from `assets/cache-sluice-icon.png`; unsigned MSIX built locally and in CI (`build/msix.ps1`, `.github/workflows/msix.yml`).
- MSIX uploaded and validated in submission 1: **`CacheSluice-1.2.0-x64.msix`** (v1.2.0.0, 379.5 KB), Windows 10/11 Desktop; validation warning: `runFullTrust` requires approval. Store signs the package.
- Submission 2: **`CacheSluice-1.3.0-x64.msix`** (v1.3.0.0) uploaded/submitted 2026-12-22 and awaiting certification. Do not replace it while certification is in progress; the repository 1.3.1 build is not part of this submission.
- Pricing and availability: **free** (`USD - 直布罗陀`, base price `$0`), global markets; section complete.
- **Submitted for certification on 2026-12-15** (Submission 1): all six sections (pricing/availability, properties, age rating, package, Store listing, submission options) show **完成**; Partner Center status now shows **正在认证** (pre-processing → certification). The product will publish automatically after passing certification. No Store link yet; no approval or publication is claimed.
- Attributes: category **Utilities & tools → File manager**; privacy **No personal information**; Support info filled with website `https://github.com/dxin404/CacheSluice-c-drive-cleaner` and support contact `https://github.com/dxin404/CacheSluice-c-drive-cleaner/issues`; section complete.
- Age rating: completed IARC questionnaire (other app type; all content questions “no”); section complete.
- Store listing (English US): name CacheSluice; description, short description, features, copyright, developer `dxin404`; 1920×1080 screenshot; section complete. Chinese listing not added yet.
- Submission options: publish immediately after certification; `runFullTrust` restricted capability justification supplied (473 characters); section complete.
- Restricted capability `runFullTrust` is included in the package; justification draft is in `store/LISTING.md`; package validation showed a warning that this capability requires approval. Outcome pending.
- A **SignPath Foundation application** for code signing was **submitted on 2026-12-22 and is awaiting review**; its scope is the console `CacheSluice.exe` only (not the GUI exe or MSIX). See [SIGNPATH_APPLICATION.md](SIGNPATH_APPLICATION.md) and [CODE_SIGNING.md](../CODE_SIGNING.md).

## After certification

- If approved: Partner Center publishes automatically; capture the Store link and add it to README; verify the Store product page and installation on a clean Windows 10/11 x64 device.
- If rejected or returned: read the certification report, fix the listed issue, resubmit; do not claim publication until the Store page is live.
- Optional follow-ups: add Simplified Chinese store listing; keep the unsigned portable release separate; after 1.3.0 certification completes, prepare and submit the next validated build (the repository 1.3.4 build, or a later released build) as a new submission with a freshly captured screenshot; SignPath, if approved, remains console-only.
