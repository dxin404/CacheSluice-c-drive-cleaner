# Building CacheSluice

## Requirements

- Windows 10/11 x64 for the produced executable.
- Windows PowerShell 5.1 and .NET Framework 4.x (`csc.exe`) for building. Both are built into supported Windows versions.
- GitHub Actions `windows-2025` runners for official releases.

No Python, Node, package manager, network access, or downloaded binaries are required to build. (Tests/CI need Python 3 with numpy only for the content-CNN generator/sampling reproducibility checks; build itself does not.)

**Version single source:** `version.json` at the repository root is the only version input (currently `1.3.2`). `build.ps1`, `build-gui.ps1` and `msix.ps1` default to it and reject a mismatched `-Version`; `build.ps1`/`build-gui.ps1` also verify the source constants (`lib/Engine.ps1` `$script:CacheSluiceToolVersion`, `build/GuiHost.cs` `AppVersion`), and `msix.ps1` verifies `msix/Package.appxmanifest`. To release a new version, bump `version.json` and all those constants together.

## Build

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build.ps1 -Version 1.3.2
```

Output: `dist\CacheSluice.exe` (single file, ~340 KB) with:

- a C# host (`build/Host.cs`) compiled with `csc.exe`;
- the PowerShell engine (`lib/*.ps1` + `build/menu.ps1`) embedded as `CacheSluiceMenu.ps1`;
- the in-process C# helpers `build/NtfsCompression.cs` (experimental NTFS transparent compression, `FSCTL_SET_COMPRESSION`) and `build/ContentCnn.cs` (experimental KB content-CNN inference), compiled into both hosts — no external processes, no extra runtime;
- `config/rules.json` and `config/guidance.json` embedded;
- PE metadata: `ProductName = CacheSluice`, `ProductVersion = <version>`, `CompanyName = CacheSluice Contributors`.

The GUI build (`build-gui.ps1`) additionally embeds `config/cache-content-cnn.json` (and `cache-classifier.json`); the command fails if the model file is missing. The model is reproducible with `ml/gen_content_dataset.py` + `ml/train_content_cnn.py` (see `ml/README.md`; requires Python+numpy only at development/training time, not at build or run time).

`build.ps1` generates `build/AssemblyInfo.generated.cs` and `build/CacheSluiceMenu.ps1`; `build-gui.ps1` generates `build/CacheSluiceGui.ps1` and the assembly info; all are git-ignored. The build fails if the PE metadata does not match version.json or the source version constants. `build-gui.ps1` copies the exe to the repository root only for the current `version.json` default build. `build/msix.ps1` stages in a temporary directory under `%TEMP%` and does not modify tracked `msix/` files.

At runtime the host extracts the embedded files to a temporary working directory, runs the menu in an in-process PowerShell runspace, and deletes the temporary directory on exit. It launches no external PowerShell process.

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-AllTests.ps1
```

The four suites create disposable fixtures under `%TEMP%` and never touch real caches; CI runs all four suites (plus artifact smoke checks) on every push and pull request. See [TESTING.md](TESTING.md) for coverage and the Python setup for the content-CNN suite.

## CI and release workflows

- `.github/workflows/ci.yml`: all four test suites (Python/numpy set up; content suite required not to skip) + unsigned CLI/GUI build + PE metadata/hash + CLI menu smoke verification on every push/PR.
- `.github/workflows/msix.yml`: all four suites + GUI + unsigned MSIX + verifies MSIX contains the same GUI exe and manifest version; uploads only after checks pass.
- `.github/workflows/unsigned-release.yml`: manual, unsigned pre-release; runs all four suites and artifact smoke before building/staging/publishing.
- `.github/workflows/release.yml`: signed console release via SignPath Foundation after application approval; runs all four suites and artifact smoke before uploading for signing; requires repository secrets/variables documented in `CODE_SIGNING.md` and manual approval of each signing request. SignPath scope is the console `CacheSluice.exe` only.
- `tests/Verify-Artifacts.ps1`: shared artifact smoke used by the workflows (PE ProductName/ProductVersion, SHA-256, CLI menu start/exit, optional MSIX hash/manifest checks).

## Reproducibility notes

- Builds run only on GitHub-hosted Windows runners from a tagged commit; no prebuilt artifacts or downloaded binaries are used.
- The build is source-derived and version-pinned, but csc/Authenticode signing does not provide bit-for-bit reproducibility guarantees; SignPath origin verification checks the build chain and source provenance.
- Never commit `dist/` or signed binaries; release assets are attached to GitHub Releases.
