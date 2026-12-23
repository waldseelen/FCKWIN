<p align="center">
  <img src="assets/fckwin-banner.svg" alt="FCKWIN: Your PC. Your rules. Reversible." width="100%">
</p>

# FCKWIN

**I bought the hardware. I paid for the license. Stop installing TikTok, Copilot, and Microsoft Edge on my computer while I sleep.**

FCKWIN is a transparent Windows 10/11 debloat and privacy tool written in pure **Windows PowerShell 5.1 + declarative JSON**. No compiled `.exe`, no `irm | iex`. It is aggressive toward forced bloat, telemetry and ads, and strict about one thing: **every change it makes can be undone exactly.**

> [!NOTE]
> The legacy v1 engine (bulk Apply, ACL locks, the `\FCKWIN\SelfHeal` watchdog) is no longer reachable from `fckwin.bat` / `fckwin.ps1`. Its module code in `modules/` only feeds the v2 catalog and inventory. Values v1 already set can be taken over with `-Adopt`.

---

## What It Covers

| Resource | Actions | What Undo restores |
| :--- | ---: | :--- |
| Registry policies and settings (`DWORD`) | 64 | The exact prior value, or removes it if it was absent |
| Service start modes (`svc_*`) | up to 58 | The prior start mode, including delayed auto-start |
| Per-user service templates (`usvc_*`) | up to 7 | The template `Start` value; applies at next sign-in |
| Scheduled tasks (`task_*`) | up to 35 | The task's enabled state |
| AppX packages (current user) | per package | **No Undo** |

Areas: Copilot, Recall, Click to Do and other Windows AI features; telemetry, CEIP, app compatibility and error-report data; Start, lock-screen, Spotlight and search ads; Widgets and news; Edge sidebar, shopping and personalization; OneDrive and Teams auto-install; Explorer and taskbar quality-of-life; selected services and diagnostic tasks. "Up to" counts depend on what is installed.

**Never touched:** Defender, SmartScreen, UAC, firewall, BitLocker, EdgeUpdate, Windows Update delivery, and security or update services. Debloating that weakens the machine is not debloating.

## Safety Model

- **Read-only by default.** Double-clicking `fckwin.bat` on an interactive terminal opens a read-only dashboard menu (`lib/Menu.ps1`) with live counts, profile batch, module browsing, history, adopt and guard controls. Piped stdin or `-Audit` prints pure read-only output. Audit, browsing and `-DryRun` write nothing: no registry, files, tasks or logs.
- **Explicit changes only.** `-Apply` and `-Undo` need one `-Action`, one `-Package` or one risk `-Profile`, and a typed confirmation.
- **Batch by profile.** `-Apply|-Undo -Profile Minimal|Balanced|Advanced` (optionally narrowed by `-Module`) previews every item, prints a summary, then asks once for `Apply-<Profile>` or `Undo-<Profile>`. Each item is still its own transaction, and one failure does not stop the rest (exit `1` if any item failed). Batch Apply leaves alone anything you deliberately undid; re-apply those with `-Action`. Batch Undo touches only items with a backup and skips items that local Group Policy may re-apply.
- **Transaction per value.** Before writing, the prior value is journaled under `HKCU|HKLM\Software\FCKWIN\JournalV1`. The new value is re-read and verified.
- **Honest Undo.** Undo restores the journaled prior value only if the live value is still what FCKWIN wrote. Otherwise it refuses with `CONFLICT`.
- **Crash recovery.** An interrupted Apply or Undo is detected (`INTERRUPTED`), and Undo reconciles it.
- **Escape hatch.** `-Forget` discards a stuck or corrupt backup without touching the live value.
- **Adopt.** `-Adopt` starts guarding values that are already at target (for example, set by v1) without changing them. Undo then restores the catalog's Windows default (services, tasks), removes the value (policies), or otherwise keeps the current value and stops guarding it.
- **Watchdog v2 (opt-in).** `-InstallGuard` copies FCKWIN to `C:\Program Files\FCKWIN` (admin-only ACL, verified) and registers `\FCKWIN\GuardMachine` (SYSTEM: at logon, daily 03:30, and after Windows Update) and `\FCKWIN\GuardUser` (signed-in user: at logon). They reassert only values you applied or adopted, with targets from the code catalog, never from the journal. A manual change to a guarded value is reverted, so Undo it in FCKWIN instead.
- **Local Group Policy caveat.** Values also stored in `C:\Windows\System32\GroupPolicy\*\Registry.pol` may be rewritten by Windows on policy refresh. Audit marks them as pinned, and Undo warns.
- **Blocked hosts.** Writes are refused under SYSTEM and in 32-bit PowerShell on 64-bit Windows.

## Usage

```bat
:: Interactive dashboard (default on a terminal with no arguments)
fckwin.bat
fckwin.bat -Menu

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
fckwin.bat -Undo  -Action svc_Spooler

:: List actions that have a backup / drop a stuck backup
fckwin.bat -History
fckwin.bat -Forget -Action HideFileExt

:: Remove one AppX package for the current user (no Undo)
fckwin.bat -Apply -Package <PackageFullName> -DryRun

:: Guard values that are already at target (preview first)
fckwin.bat -Adopt -DryRun
fckwin.bat -Adopt

:: Watchdog v2 (elevated)
fckwin.bat -InstallGuard
fckwin.bat -RemoveGuard

:: Legacy v1 watchdog (elevated)
fckwin.bat -PauseWatchdog
fckwin.bat -RemoveWatchdog

:: Interactive picker
fckwin.bat -Menu
```

Option names are case-insensitive and `--name` works as `-Name`. Machine-scope actions need an elevated prompt; the launcher does not self-elevate. Exit codes: `0` success, `1` refused or failed (`CODE - reason` on stderr), `2` invalid arguments.

## Tests

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Run.ps1
```

Transaction and batch tests run against an in-memory registry double. Catalog and CLI tests read the live machine but only use dry runs and invocations that fail before any write.

## Not Verified

Windows 10, Windows 11 Home and Enterprise editions, builds other than the development machine, domain or MDM-managed machines, and multi-user systems are untested. Some policies only take effect on Enterprise and Education editions; their descriptions say so.

## Project Docs

[`ARCHITECTURE.md`](ARCHITECTURE.md) · [`SPEC.md`](SPEC.md) · [`MEMORY.md`](MEMORY.md) · [`PROGRESS.md`](PROGRESS.md) · [`CLAUDE.md`](CLAUDE.md) (agent rules)

Legacy v1 design: [`AUDIT_MATRIX.md`](AUDIT_MATRIX.md), [`CONFLICT_AND_RISK_REPORT.md`](CONFLICT_AND_RISK_REPORT.md), [`ARCHITECTURE_BLUEPRINT.md`](ARCHITECTURE_BLUEPRINT.md).
