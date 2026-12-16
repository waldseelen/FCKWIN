# ARCHITECTURE.md

## Directory Tree

```
fckwin.bat              Launcher: powershell.exe -ExecutionPolicy Bypass -File lib\Launcher.ps1
lib/Launcher.ps1        Ordinal option parser (rejects unknown options and unsafe values, exit 2)
fckwin.ps1              CLI entry: mode validation, confirmation, locks, dispatch
lib/Transactions.ps1    Value read/write dispatch, journal, transaction, reassert, adopt, Stop-Fck
lib/Batch.ps1           Profile batch: preview all, one confirmation, per-item transactions
lib/Plan.ps1            Catalog assembly (Get-FckActions) and display (Show-FckAction)
lib/Catalog.ps1         Dot-sources helpers and modules; builds the read-only context
lib/Services.ps1        Service start-mode resource + per-user service templates
lib/Tasks.ps1           Scheduled-task enabled-state resource (Task Scheduler COM)
lib/PolicyFile.ps1      Read-only Registry.pol parser -> pinned set
lib/Guard.ps1           Locks, ACL checks, watchdog v2 install/remove/run
lib/WatchdogControl.ps1 Legacy v1 SelfHeal task detection, pause, removal
lib/Common.ps1, PolicyEngine.ps1, Backup.ps1, EdgeHelpers.ps1   Legacy v1 helpers
modules/*.ps1           Legacy v1 modules; v2 uses only their entry builders and inventory
config/*.json           Declarative catalogs: policies, services/tasks, apps, hosts, profile
tests/                  Run.ps1 (live read-only + CLI), Transactions.Tests.ps1 (in-memory)
assets/                 Icon, README banner, console ASCII banner
```

## Layers and Data Flow

1. **Boundary.** `Launcher.ps1` parses `args` ordinally and forwards only known options. `fckwin.ps1` validates mode combinations, blocks SYSTEM and WOW64 for writes, and raises `INVALID_*` before any read of system state.
2. **Catalog.** `Get-FckActions` builds immutable items from `config/` plus code tables: registry policies (DWord, whitelisted paths), services, user service templates, scheduled tasks. Each item carries `Id, Module, Path, Name, Target, [Default], Impact, Risk, Scope, Pinned, NeedsAdmin` and a resource discriminator (`Service`, `TaskPath`/`Task`, or neither for registry).
3. **Engine.** `Invoke-FckTransaction` reads the live value, writes a `Pending` journal record (`Before`, `After`), writes the target, re-reads to verify, then marks `Applied`. Restore runs `Restoring` → write `Before` → verify → `Restored`. `Read-FckValue`/`Write-FckValue` dispatch on the resource discriminator to registry, `sc.exe`, or Task Scheduler COM.
4. **Journal.** `HKCU|HKLM\Software\FCKWIN\JournalV1`, value name = SHA-256 of `Path|Name`, data = JSON record. Machine journal ACL must be admin/SYSTEM-only.
5. **Guard.** `\FCKWIN\GuardMachine` (SYSTEM; logon, daily 03:30, Windows Update event 19 + 10 min) and `\FCKWIN\GuardUser` (Users group, logon) run the installed copy in `C:\Program Files\FCKWIN` with `-Guard Machine|User`. Each takes its lock, then calls `Invoke-FckReassert` for every catalog item with an `Applied` record.

## Concurrency

- `Global\FCKWIN_V2_Machine` mutex (admin/SYSTEM DACL, owner-checked) for machine-scope writes and guard control.
- `Local\FCKWIN_V2_User_<SID>` mutex for current-user writes.
- `Assert-FckWatchdogIdle` refuses writes while the legacy v1 SelfHeal task is enabled, running, or unreadable.

## Third-Party / OS Services

Windows registry API, Service Control Manager (`sc.exe`), Task Scheduler 2.0 COM (`Schedule.Service`), Task Scheduler PowerShell cmdlets (guard registration only). No network calls.
