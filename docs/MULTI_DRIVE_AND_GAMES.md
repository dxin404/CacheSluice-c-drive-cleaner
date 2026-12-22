# Multi-drive support and game-player protections

## Multi-drive (local fixed drives)

- `Get-CacheSluiceFixedDriveRoots` enumerates ready fixed drives; tests can override with `CACHESLUICE_TEST_FIXED_DRIVES` only when `CACHESLUICE_TEST_HARNESS=1` is also set (test hook, not a security boundary).
- `Test-CacheSluicePathAllowed` now allows local fixed drives instead of hard-coding `C:\`. Network, removable, optical and unknown drives are rejected.
- Every fixed drive root, system directory (`Windows`, `Program Files`, `ProgramData`, `Users`, `Recovery`, `Boot`, `EFI`, `$Recycle.Bin`, `System Volume Information`, update residue, etc.) is protected. `C:\Users` / drive `Users` roots are exact-only protection; user caches remain cleanable.
- App-rule roots `%FIXEDDRIVES%` and `%STEAMLIBRARIES%` are supported for schema-2 rules and validated at load time.
- **Steam**: both CLI rule C11 and GUI app rules discover Steam libraries from the Steam registry path and `libraryfolders.vdf`; `steamapps\shadercache` is scanned on all local fixed library drives. `steamapps\common`, `workshop`, `userdata`, `downloading`, `temp` are protected everywhere.
- Audit/report `drive` fields and GUI scanning remain bounded by explicit rule roots; generic fallback still only runs under `%LOCALAPPDATA%`, `%APPDATA%`, `%PROGRAMDATA%`. No whole-drive scan is introduced.

## Game-player protections

- Game launchers are marked `category: "game"` in app rules; GUI group headers render them as `游戏 · <app>`.
- Added/covered families: Steam (incl. multi-library shadercache), Epic, Battle.net, Ubisoft Connect, Riot Client, GOG GALAXY, EA app; console rules cover NVIDIA/AMD/Intel shader caches and launcher caches/logs.
- Game saves (`Saved Games`), Documents, Desktop, OneDrive, game installs (`steamapps\common`), workshop/userdata/downloading/temp are protected by PathGuard and `never` lists.
- Running game/launcher processes are skipped; process snapshots refresh before apply.
- Remaining work for a dedicated game view: user-facing filter/category selector and per-game grouping; current UI already marks game groups and applies the protections above.

## Validation

- `tests/Run-Tests.ps1`: multi-drive allowlist, non-fixed drive rejection, drive-root/system protection on another drive, Steam game-file protection, process refresh.
- `tests/Run-DiscoveryTests.ps1`: Steam library shadercache discovery via fixture, protected common directory, schema v2/rules count, classifier safety.
