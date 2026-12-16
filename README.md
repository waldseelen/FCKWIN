# FCKWIN

**I bought the hardware. I paid for the license. Stop installing TikTok, Copilot, and Microsoft Edge on my computer while I sleep.**

FCKWIN is a transparent Windows 10/11 debloat and privacy tool written in pure **Windows PowerShell 5.1 + declarative JSON**. No compiled `.exe`, no `irm | iex`.

> [!WARNING]
> **Engine v2 (transactional) is in progress.** The entry point now exposes only changes it can back up, verify and undo. The legacy v1 engine (12 modules with bulk Apply, a SYSTEM Watchdog, ACL locks and package removal) is no longer reachable from `fckwin.bat` / `fckwin.ps1`. Its module code remains in `modules/` and is used only to build the v2 catalog and inventory. Changes made earlier by v1 have no v2 backup and cannot be undone by v2.

---

## Safety Model

- **Audit by default.** With no operation, FCKWIN only reads. Audit and `-DryRun` write nothing: no registry, files, tasks or logs.
- **Explicit changes only.** `-Apply` and `-Undo` need one `-Action`, one `-Package` or one risk `-Profile`, and a typed confirmation.
- **Batch by profile.** `-Apply|-Undo -Profile Minimal|Balanced|Advanced` (optionally narrowed by `-Module`) previews every item, then asks once for `Apply-<Profile>` or `Undo-<Profile>`. Each item is still its own transaction, and a failure does not stop the rest (exit `1` if any item failed or could not be checked). Skipped: items needing elevation in an unelevated prompt, conflicts, and, on Undo, items that local Group Policy may re-apply. Batch Undo touches only items with a backup.
- **Transaction per value.** Before writing, the prior value (type and data, or "absent") is journaled under `HKCU|HKLM\Software\FCKWIN\JournalV1`. The new value is re-read and verified.
- **Honest Undo.** Undo restores the journaled prior value only if the live value is still what FCKWIN wrote. Otherwise it refuses with `CONFLICT`.
- **Crash recovery.** An interrupted Apply or Undo is detected (`INTERRUPTED`), and Undo reconciles it.
- **Escape hatch.** `-Forget` discards a stuck or corrupt backup without touching the live value. Undo is then no longer possible for that item.
- **Watchdog v2 (opt-in).** `-InstallGuard` copies FCKWIN to `C:\Program Files\FCKWIN` (admin-only ACL, verified) and registers two tasks. `\FCKWIN\GuardMachine` runs as SYSTEM for HKLM values at logon, daily at 03:30 and after Windows Update event 19. `\FCKWIN\GuardUser` runs as the signed-in user for HKCU values at logon. They reassert only values you applied or adopted, taking targets from the code catalog, never from the journal. Undo or Forget stops guarding a value. A deliberate manual change to a guarded value will be reverted, so Undo it first. Logs: `C:\Program Files\FCKWIN\logs` and `%LOCALAPPDATA%\FCKWIN`.
- **Adopt.** `-Adopt` starts guarding values that are already at target, for example values set by v1, without changing them. Their prior value is unknown, so Undo removes the value and Windows uses its default.
- **Local Group Policy caveat.** Policy values also stored in `C:\Windows\System32\GroupPolicy\*\Registry.pol`, as v1 did, may be rewritten by Windows on policy refresh, so an Undo of such a value may not last until the `Registry.pol` entry is removed. Audit marks these values, and Undo warns before it proceeds. `HKCU\Software\Policies` values need an elevated prompt, and the user guard only logs their drift.
- **Legacy Watchdog guard.** If the v1 task `\FCKWIN\SelfHeal` is enabled, running, or cannot be inspected (standard user), changes are refused. `-PauseWatchdog` and `-RemoveWatchdog` manage it.
- **Excluded by design.** Defender, BitLocker, EdgeUpdate, security and update services, scheduled tasks (not yet migrated), ACLs, file moves (OneDrive), browser removal and bulk cleanup are not offered.
- **Blocked hosts.** Writes are refused under SYSTEM. A 32-bit PowerShell on 64-bit Windows sees a redirected registry, so every operation is refused there, Audit included.

## Catalog

The catalog holds 64 whitelisted `DWORD` registry actions and up to 58 service start-type actions (`svc_<name>`). Only services from `config/services-tasks.json` that are listed in `lib/Services.ps1` and installed on this machine are offered. A service value is its start mode, including delayed auto-start, so Undo restores `AutomaticDelayed` exactly. Writes go through the Service Control Manager (`sc.exe config`). Adopting a service records the Windows default from the config as its prior value, so Undo re-enables it (for example `fckwin.bat -Undo -Action svc_Spooler` restores printing). Each action shows its impact, scope (`Current user` or `Machine/Admin`), risk, current value, and backup status. Profile flags in `config/profile.json` do not change the catalog.

Modules with inventory only: `Appx` (per-package, current-user removal with **no Undo**), `OneDrive` (shell folder paths, no migration), `Edge` (presence and WebView2 version), `Maintenance` (temp size estimate), and `Watchdog` (task state).

## Usage

```bat
:: Audit everything, or one module (read-only)
fckwin.bat -Audit
fckwin.bat -Audit -Module AI

:: Profiles: Minimal = Low risk only, Balanced = no High risk, Advanced = all
fckwin.bat -Audit -Profile Minimal

:: Preview, then apply / undo a whole profile with one confirmation
fckwin.bat -Apply -Profile Balanced -DryRun
fckwin.bat -Apply -Profile Balanced
fckwin.bat -Undo  -Profile Balanced
fckwin.bat -Apply -Profile Minimal -Module AI

:: Preview, then apply / undo one action
fckwin.bat -Apply -Action HideFileExt -DryRun
fckwin.bat -Apply -Action HideFileExt
fckwin.bat -Undo  -Action HideFileExt

:: List actions that have a backup
fckwin.bat -History

:: Drop a stuck backup (keeps the current value)
fckwin.bat -Forget -Action HideFileExt

:: Remove one AppX package for the current user (no Undo)
fckwin.bat -Apply -Package <PackageFullName> -DryRun

:: Guard values that are already at target (preview first)
fckwin.bat -Adopt -DryRun
fckwin.bat -Adopt -Module AI

:: Watchdog v2 (elevated)
fckwin.bat -InstallGuard -DryRun
fckwin.bat -InstallGuard
fckwin.bat -RemoveGuard

:: Legacy v1 Watchdog (elevated)
fckwin.bat -PauseWatchdog
fckwin.bat -RemoveWatchdog

:: Interactive picker
fckwin.bat -Menu
```

`--name` is accepted as a synonym for `-Name`. Option names are case-insensitive. Machine-scope actions need an elevated prompt, and the launcher does not self-elevate. A standard user cannot read the legacy SYSTEM task. If that task exists, every Apply, Undo and Forget from an unelevated prompt is refused with `WATCHDOG_UNKNOWN`, including current-user actions. Run `-Audit` elevated once and pause the task. Exit codes: `0` success, `1` refused or failed (message `CODE - reason` on stderr), `2` invalid arguments.

## Tests

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Run.ps1
```

The transaction tests run against an in-memory registry double, so the real registry is never touched. CLI tests use only dry runs and invocations that fail before any write.

## Not Verified

Real Apply and Undo have not been run on an isolated VM. Windows 10, Windows 11 24H2 and 26H2, Home and Enterprise editions, domain or MDM-managed machines, and multi-user systems are untested.

## Engineering Docs (legacy v1 design)

- [`AUDIT_MATRIX.md`](AUDIT_MATRIX.md)
- [`CONFLICT_AND_RISK_REPORT.md`](CONFLICT_AND_RISK_REPORT.md)
- [`ARCHITECTURE_BLUEPRINT.md`](ARCHITECTURE_BLUEPRINT.md)
