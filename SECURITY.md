# Security Policy

## Reporting a vulnerability

Please report security issues **privately** through GitHub's Private Vulnerability Reporting on the repository:

<https://github.com/dxin404/CacheSluice-c-drive-cleaner/security/advisories/new>

Do not open a public issue for an exploitable problem. Include the CacheSluice version, Windows build, actions performed, the rule ID (if relevant), and the observed behavior. Do not attach personal files or chat/draft data; a redacted path or synthetic reproduction is preferred.

This is a volunteer single-maintainer project with no bug bounty and no formal SLA. Reports are acknowledged on a best-effort basis.

## Scope and safety model

CacheSluice is an offline cache cleaner. It is designed to:

- default to a **read-only preview** (`1` / no `-Apply`);
- never delete protected user data: chat histories, editing drafts, game saves, browser profiles/cookies/logins, Office/OneNote documents, system installation/repair data;
- skip rules when the corresponding app is running, and skip locked files;
- never kill processes, elevate automatically, modify the registry, install services/tasks, or invoke external cleaning tools;
- never execute downloaded code; the single-file executable embeds the reviewed PowerShell/JSON from this repository.

## Build integrity

Releases are built by GitHub Actions on GitHub-hosted Windows runners from a tagged commit. The signed Windows executable is signed by SignPath Foundation through SignPath.io after manual approval. Verify a release with:

```powershell
Get-AuthenticodeSignature .\CacheSluice-vX.Y.Z-win-x64.exe | Format-List Status, SignerCertificate
Get-FileHash .\CacheSluice-vX.Y.Z-win-x64.exe -Algorithm SHA256
```

The expected signer is **SignPath Foundation**. SHA-256 hashes are published with each release.

## Out of scope

- Deletion is irreversible for the files CacheSluice is asked to remove (caches and other explicitly listed targets). This is documented in the README and is not a vulnerability by itself.
- SmartScreen reputation warnings on first downloads are a Windows platform behavior, not a CacheSluice defect. See `CODE_SIGNING.md`.
