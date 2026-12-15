# Contributing

Thanks for helping improve CacheSluice.

## Ground rules

1. **Safety first.** Never add a rule that scans a user's home directory root, Documents, Desktop, Downloads, project folders, chat data, game saves, browser identity files, or system install/repair stores.
2. **Caches only.** New rules must target a specific cache/log/old-installer directory that the application can regenerate. If a cache is adjacent to user data, mark the rule `sensitive: true`, tier `D`, and explain the boundary.
3. **No external tools or network.** The engine must remain in-process, offline, and free of `Start-Process`/`Add-Type`/external `.exe` calls. Build-time compilation is the only place a compiler runs.
4. **No telemetry, accounts, ads, or bundled software.**
5. **Tests are required** for new handlers, path tokens, protections, or sensitive-rule behavior. Keep fixtures synthetic under `%TEMP%`; never touch real caches in tests.
6. **No personal data in issues, PRs, tests, docs, or rules.** Use generic app names and `%LOCALAPPDATA%`-style tokens; never commit hostnames, usernames, real report output, or machine-specific paths.

## Development

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\build\build.ps1 -Version 1.0.0
```

Before opening a PR, describe:

- what cache is cleaned and why it is regenerable;
- what user data sits next to it and how it is protected;
- whether it is Standard, Deep, or guidance-only;
- which test proves the behavior.

## Rule metadata

Rules live in `config/rules.json`; non-executable guidance lives in `config/guidance.json`. Rules and guidance share an ID namespace. `sensitive: true` rules must be tier `D` and are skipped by `-Yes` unless explicitly included.

## Signing

Only maintainers can approve signing requests. See [CODE_SIGNING.md](CODE_SIGNING.md). Contributors do not need signing keys; releases are built and signed from the public repository.
