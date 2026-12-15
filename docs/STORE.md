# Microsoft Store MSIX distribution

ClearC can be distributed through the Microsoft Store as an MSIX package. This is the **zero-cost, zero-SmartScreen** route for Store installs: Microsoft Store re-signs the package and hosts it; no code-signing certificate is required for submission, and personal developer registration is free.

## Why this route

- Windows SmartScreen / Smart App Control treat Store-installed MSIX packages as trusted; the Store signature covers the package (including the embedded `ClearC.exe`).
- No SignPath Foundation reputation gate; no commercial certificate purchase.
- Distribution, updates, and uninstall are handled by the Store.

Trade-offs:

- The app is no longer a portable single exe; it is installed from the Store (Start menu entry, Store updates).
- Store certification is a review process; a disk-cache cleaner, full-trust capability, and console UI can receive extra scrutiny. Approval is not guaranteed.
- Store apps cannot auto-elevate; administrator-only cleanup rules are skipped.
- The portable `ClearC.exe` release remains separate and unsigned unless later signed via SignPath/Certum/OV.

## Technical state

- Package source: `msix/` (`Package.appxmanifest` + generated assets + staged `ClearC.exe`, the exe is git-ignored).
- Build: `build/build.ps1 -Version 1.0.0` then `build/msix.ps1 -Version 1.0.0`; output `dist/ClearC-1.0.0-x64.msix`.
- Package: `runFullTrust` restricted capability; `Windows.FullTrustApplication`; Start menu entry; console window for the 1/2/3/4 menu.
- Package identity/Publisher in the manifest must be replaced with the values assigned by Partner Center before submission.
- CI: `.github/workflows/msix.yml` builds the unsigned MSIX (tests + exe + package); the Store will sign the uploaded package.
- Local sideload testing requires a trusted development certificate (admin) and is optional; Store certification itself installs the Store-signed package.

## Partner Center steps (maintainer)

1. Sign in at <https://partner.microsoft.com> / <https://storedeveloper.microsoft.com>; individual account and identity verification are complete.
2. **Apps and games → New product → App**; reserve the app name (`ClearC` preferred; fallback `ClearC Cache Cleaner`).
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

- Partner Center individual account registered and verified by the maintainer.
- App **ClearC** reserved in Partner Center (Store ID `9NJPMG5780LS`).
- Product identity: `Package/Identity/Name = isana.ClearC`; `Publisher = CN=16CBEB3E-CA4A-4125-AB75-6AA1686BEC7D`; publisher display name `isana`.
- `msix/Package.appxmanifest` updated to the assigned identity; assets generated from `assets/clear-c-icon.png`; unsigned MSIX builds locally and in CI (`build/msix.ps1`, `.github/workflows/msix.yml`).
- Store screenshot `store/screenshots/01-main-menu-1920x1080.png` produced from the real menu (no personal paths/data).
- Submission not yet started; next: upload MSIX, complete listing/age rating/`runFullTrust` notes, submit for certification.
- No SignPath application has been submitted; the Store route is the current zero-cost plan.
