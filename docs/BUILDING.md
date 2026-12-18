# Building CacheSluice

## Requirements

- Windows 10/11 x64 for the produced executable.
- Windows PowerShell 5.1 and .NET Framework 4.x (`csc.exe`) for building. Both are built into supported Windows versions.
- GitHub Actions `windows-2025` runners for official releases.

No Python, Node, package manager, network access, or downloaded binaries are required to build.

## Build

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build.ps1 -Version 1.2.0
```

Output: `dist\CacheSluice.exe` (single file, ~150 KB) with:

- a C# host (`build/Host.cs`) compiled with `csc.exe`;
- the PowerShell engine (`lib/*.ps1` + `build/menu.ps1`) embedded as `CacheSluiceMenu.ps1`;
- `config/rules.json` and `config/guidance.json` embedded;
- PE metadata: `ProductName = CacheSluice`, `ProductVersion = <version>`, `CompanyName = CacheSluice Contributors`.

`build.ps1` generates `build/AssemblyInfo.generated.cs` and `build/CacheSluiceMenu.ps1`; both are git-ignored. The build fails if the PE metadata does not match the requested version.

At runtime the host extracts the embedded files to a temporary working directory, runs the menu in an in-process PowerShell runspace, and deletes the temporary directory on exit. It launches no external PowerShell process.

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
```

The fixture is created under `%TEMP%` using environment overrides and never touches real caches. The last local run is recorded in `build/test-output.txt` (git-ignored); CI runs the same suite on every push and pull request.

## CI and release workflows

- `.github/workflows/ci.yml`: tests + unsigned build + PE metadata verification on every push/PR.
- `.github/workflows/unsigned-release.yml`: manual, unsigned pre-release for evaluation and the SignPath "released" requirement.
- `.github/workflows/release.yml`: signed release via SignPath Foundation after application approval; requires repository secrets/variables documented in `CODE_SIGNING.md` and manual approval of each signing request.

## Reproducibility notes

- Builds run only on GitHub-hosted Windows runners from a tagged commit; no prebuilt artifacts or downloaded binaries are used.
- The build is source-derived and version-pinned, but csc/Authenticode signing does not provide bit-for-bit reproducibility guarantees; SignPath origin verification checks the build chain and source provenance.
- Never commit `dist/` or signed binaries; release assets are attached to GitHub Releases.
