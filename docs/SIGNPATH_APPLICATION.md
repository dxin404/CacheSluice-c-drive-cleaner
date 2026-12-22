# SignPath Foundation application — working draft

Repository: <https://github.com/dxin404/CacheSluice-c-drive-cleaner>  
License: MIT  
Maintainer: dxin404 ([@dxin404](https://github.com/dxin404))  
Application: <https://signpath.org/apply> (submitted by the maintainer; fields verified against the live form at submission time)

> **Honesty note.** CacheSluice is a new, single-maintainer project. Public reputation (stars/downloads/external mentions) is currently minimal. The application must state this truthfully. SignPath Foundation requires "certain verifiable reputation" for executable software and may decline; a later re-application with real usage evidence is possible. Do not inflate numbers or claim prior users.
>
> **Current status (2026-12-22): application submitted 2026-12-22, awaiting SignPath Foundation review.** The repository is public, MIT-licensed, has released builds (v1.2.0 live in the Microsoft Store; v1.3.0 unsigned GitHub pre-release), and maintainer GitHub MFA is enabled. **Signing scope:** the artifact configuration (`.signpath/artifact-configuration.xml`) and `release.yml` cover **only the console `CacheSluice.exe`**. The GUI `CacheSluice.Gui.exe` (GitHub root/pre-release asset) is not signed by SignPath (remains unsigned on GitHub); the Microsoft Store MSIX contains the GUI and is signed by Microsoft Store when accepted. No release is described as signed until a valid Authenticode signature from SignPath Foundation exists.
>
> **Historical draft status (2026-12-15, kept for history):** repository public with one unsigned pre-release (`v1.0.0`); the draft below was prepared before submission and its reputation text reflects the 2026-12-15 snapshot — it is not a current status claim.

## Form fields

| Field | Value |
|---|---|
| Project Name | `CacheSluice` |
| Repository URL | `https://github.com/dxin404/CacheSluice-c-drive-cleaner` |
| Homepage URL | `https://github.com/dxin404/CacheSluice-c-drive-cleaner` |
| Download URL | `https://github.com/dxin404/CacheSluice-c-drive-cleaner/releases` |
| Privacy Policy URL | `https://github.com/dxin404/CacheSluice-c-drive-cleaner/blob/main/PRIVACY.md` |
| Code signing policy URL | `https://github.com/dxin404/CacheSluice-c-drive-cleaner/blob/main/CODE_SIGNING.md` |
| Wikipedia URL | (empty) |
| Tagline | Open-source Windows cache cleaner with read-only preview, hard-coded data protections, and no telemetry |
| Category | Utilities |
| Maintainer type | Individual |
| Build system | GitHub Actions |
| First name / Last name | _maintainer legal name (provided at submission)_ |
| Email | _maintainer contact email (provided at submission)_ |
| Company Name | (empty) |
| Primary Discovery Channel | GitHub / search / community — state the real channel |
| Exact license type | MIT License |
| Signing status at submission | Submitted 2026-12-22; awaiting review; scope: console `CacheSluice.exe` only |
| Signing scope matrix | SignPath: console `CacheSluice.exe` only · Store: MSIX/GUI · GitHub GUI `CacheSluice.Gui.exe`: unsigned |

## Project description (draft, ~156 words)

CacheSluice is an open-source Windows disk-cache cleaner for individual PC users. It is distributed as a single portable executable (`CacheSluice.exe`, x64) that embeds a PowerShell cleaning engine and JSON rule set inside a small C# host. Users can first run a read-only preview, then choose standard or deep cleanup; protected user data such as chat histories, editing drafts, game saves, browser profiles, and Office files is never automatically deleted. CacheSluice does not install services, change startup entries, edit the registry, download updates, make network connections, or run external cleanup tools. Every release is built from the public source repository on GitHub-hosted Windows runners by a committed PowerShell/C# build script, with no downloaded binaries or caches. We ask SignPath Foundation to sign only the Windows x64 PE executable `CacheSluice.exe` so users can verify its publisher and origin instead of seeing an unknown-publisher warning. The project is fully open source, has no telemetry, and collects no user data.

## Reputation (historical snapshot from the 2026-12-15 draft; not current)

At the time of the 2026-12-15 draft (initial release day; submitted 2026-12-22 with updated real values outside this repository record):

```text
Public GitHub repository since 2026-12-15. As of <DATE>, the repository has
1 public release (v1.0.0, an unsigned pre-release for evaluation), 0 stars,
0 forks, and <DOWNLOADS> downloads of the Windows executable. External
mentions / issues / pull requests from users outside the project: none yet.
Every release is built from the tagged commit by the public GitHub Actions
workflow using only GitHub-hosted Windows runners; source, build scripts,
artifact configuration, and release hashes are public.

CacheSluice is a new project. It is not a commercial product and has no telemetry,
ads, bundles, or network features. The purpose of this application is to
establish a verifiable publisher and source-to-binary link before wider
distribution. If our current public evidence is not sufficient, we would
appreciate specific guidance on what additional evidence would help; we are
prepared to reapply after meeting it.
```

> Update this section with **real** stars, forks, download counts and links immediately before submitting. The initial unsigned release is for collecting this evidence; it is not a claim of existing reputation.

## Why we need code signing (draft)

```text
CacheSluice is currently distributed as an unsigned executable. On Windows 11,
unsigned binaries trigger SmartScreen "Windows protected your PC" and may be
blocked by Smart App Control or enterprise policy. Users cannot verify who
built the binary or whether it matches the public source. This is a significant
barrier for a small utility-style open-source project whose users are individual
PC owners, not developers.

Signing with SignPath Foundation gives users a verifiable publisher identity and
a verifiable link between the released CacheSluice.exe and the public GitHub
repository and GitHub Actions build. We understand that OV-level signing does
not guarantee the immediate removal of SmartScreen warnings for a new file; we
will keep the same publisher identity across releases and document how users
can inspect the signature and SHA-256 hash. We are applying to the Foundation
because, as an individual developer in mainland China, a commercial code-signing
certificate is a substantial cost for a free utility.
```

## Maintenance commitment (draft)

```text
CacheSluice is maintained by dxin404 (@dxin404). I commit to keeping the public
repository active, reviewing issues and pull requests, publishing bug and
security fixes as new releases, and keeping the build workflow and GitHub
Actions dependencies current. Every release will be built by the committed
GitHub Actions workflow from a tagged commit on GitHub-hosted runners and
manually approved for signing in SignPath. I will not add telemetry, advertising,
bundled offers, or commercial dual licensing. Security reports can be sent
privately through GitHub Security Advisories; I will acknowledge them on a
best-effort basis (no formal SLA).
```

## Review-risk notes

- **Cleaner/PUP scrutiny:** CacheSluice only deletes caches; preview is read-only; protected workspaces are hard-coded; no process killing, no auto-elevation, no registry/service/task writes, no external cleaners, no bundled offers.
- **Irreversible deletion:** README and CODE_SIGNING state that cache deletion is irreversible and what is never touched. The menu's `1` is a read-only preview; `2`/`3` are explicit cleanup choices.
- **PowerShell host:** the embedded script is public source compiled into the exe via `csc /resource`, executed in an in-process runspace; no external PowerShell child, no downloaded script, no network.
- **Signature expectations:** SignPath Foundation issues an OV-level certificate published as `SignPath Foundation`; first-download SmartScreen warnings may still occur until reputation accumulates. We will not claim otherwise.
- **Artifact metadata:** `ProductName = CacheSluice`, `ProductVersion = <version>`, enforced by `.signpath/artifact-configuration.xml` and the release workflow.

## Pre-submission checklist

- [x] LICENSE / README / PRIVACY / SECURITY / CODE_SIGNING / CHANGELOG committed.
- [x] Repository public; no personal data or real scan reports in history (`git log --all --stat`); all branch/tag refs were rewritten and force-pushed on 2026-12-22 to remove the earlier local-machine path. (GitHub may retain cached unreachable objects by SHA until a support purge.)
- [x] Public unsigned release with `CacheSluice.exe`, SHA-256, and an honest unsigned label.
- [x] CI workflow, unsigned release workflow, signed release workflow and `.signpath/artifact-configuration.xml` committed.
- [x] Build on GitHub-hosted runner verifies `ProductName`/`ProductVersion`.
- [x] Maintainer name/email and MFA ready; GitHub 2FA enabled.
- [x] Application submitted 2026-12-22; awaiting review; no invented reputation.
- [ ] After approval: configure SignPath organization/project/policy/artifact config (console `CacheSluice.exe` only), GitHub secrets/variables, approve manually, publish signed release, verify `Get-AuthenticodeSignature`.
