# Microsoft Store MSIX distribution

> **Legacy-name notice (2026-12-15):** The Store product currently in certification is **`ClearC` 1.0.0** (Store ID `9NJPMG5780LS`), submitted under the old name. This repository was renamed to **CacheSluice** to avoid conflict with an existing ClearC product. The `isana.CacheSluice` identity in `msix/Package.appxmanifest` is a **draft for a future product only** — do not upload it to the existing Store product, and do not replace the submitted 1.0.0 package. A CacheSluice Store product/name reservation and new submission have not been started.

CacheSluice can be distributed through the Microsoft Store as an MSIX package. This is the **zero-cost, zero-SmartScreen** route for Store installs: Microsoft Store re-signs the package and hosts it; no code-signing certificate is required for submission, and personal developer registration is free.

## Why this route

- Windows SmartScreen / Smart App Control treat Store-installed MSIX packages as trusted; the Store signature covers the package (including the embedded `CacheSluice.exe`).
- No SignPath Foundation reputation gate; no commercial certificate purchase.
- Distribution, updates, and uninstall are handled by the Store.

Trade-offs:

- The app is no longer a portable single exe; it is installed from the Store (Start menu entry, Store updates).
- Store certification is a review process; a disk-cache cleaner, full-trust capability, and console UI can receive extra scrutiny. Approval is not guaranteed.
- Store apps cannot auto-elevate; administrator-only cleanup rules are skipped.
- The portable `CacheSluice.exe` release remains separate and unsigned unless later signed via SignPath/Certum/OV.

## Technical state

- Package source: `msix/` (`Package.appxmanifest` + generated assets + staged `CacheSluice.exe`, the exe is git-ignored).
- Build: `build/build.ps1 -Version 1.0.0` then `build/msix.ps1 -Version 1.0.0`; output `dist/CacheSluice-1.0.0-x64.msix`.
- Package: `runFullTrust` restricted capability; `Windows.FullTrustApplication`; Start menu entry; console window for the 1/2/3/4 menu.
- Package identity/Publisher in the manifest must be replaced with the values assigned by Partner Center before submission.
- CI: `.github/workflows/msix.yml` builds the unsigned MSIX (tests + exe + package); the Store will sign the uploaded package.
- Local sideload testing requires a trusted development certificate (admin) and is optional; Store certification itself installs the Store-signed package.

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

- **Legacy submission created and submitted for certification on 2026-12-15** under the product name **ClearC** (Store ID `9NJPMG5780LS`); Partner Center shows certification/pre-processing in progress. No Store link yet; no approval or publication is claimed. This submission is left untouched by the CacheSluice rename.
- Status timeline shown: submission accepted; pre-processing and certification in progress; Partner Center says certification usually takes hours, up to 3 business days.
- Partner Center individual account registered and verified by the maintainer.
- **No CacheSluice Store product/name reservation exists yet.** The repo's draft manifest uses `isana.CacheSluice` only as a placeholder; the legacy product identity is `isana.ClearC` and must not be assumed to match.
- `msix/Package.appxmanifest` (draft) uses `isana.CacheSluice` / `DisplayName CacheSluice`; assets generated from `assets/cache-sluice-icon.png`; unsigned MSIX built locally and in CI (`build/msix.ps1`, `.github/workflows/msix.yml`).
- MSIX uploaded and validated: `CacheSluice-1.0.0-x64.msix` (v1.0.0.0, 364.4 KB). Store will sign the package.
- Pricing and availability: **free** (`USD - 美国`, base price `$0`), global markets; section complete.
- Properties: category **Utilities & tools** → **Backup & manage**; privacy policy URL, website, support URL supplied; section complete.
- Age rating: completed IARC questionnaire (other app type; all content questions “no”); preview ratings include **IARC 3+ / Microsoft Store 3+ / ESRB Everyone / PEGI 3 / USK 0**; IARC terms accepted; section complete.
- Store listing (English US): name CacheSluice; description, short description, feature/keywords not required, 1920x1080 screenshot `store/screenshots/01-main-menu-1920x1080.png`, developer “CacheSluice Contributors”, copyright; section complete. Chinese store listing not added yet.
- Submission options: immediate publish after certification; `runFullTrust` restricted capability justification submitted (495 characters; must be ≤500); section complete.
- Restricted capability `runFullTrust` is included in the certification review; package validation showed a warning that this capability requires approval. Outcome pending.
- No SignPath application has been submitted; the Store route is the current zero-cost plan.

## After certification

- If approved: Partner Center publishes automatically; capture the Store link and add it to README; verify the Store product page and installation on a clean Windows 10/11 x64 device.
- If rejected or returned: read the certification report, fix the listed issue, resubmit; do not claim publication until the Store page is live.
- Optional follow-ups: add Simplified Chinese store listing; keep the unsigned portable release separate; SignPath remains deferred.
