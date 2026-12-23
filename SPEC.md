# SPEC.md

## Value Model

A value is `{ Kind, Data }`:

| Kind | Data | Resource |
| :--- | :--- | :--- |
| `Absent` | `$null` | Registry value does not exist |
| `DWord` | int32 | Registry |
| `String`, `ExpandString` | string | Registry (journal `Before` only) |
| `Service` | `Automatic`, `AutomaticDelayed`, `Manual`, `Disabled`, `Boot`, `System` | Service start mode (`Start` + `DelayedAutostart`) |
| `Task` | `Enabled`, `Disabled` | Scheduled task enabled state |

Data comparisons are case-sensitive; any other Kind/Data raises `UNSUPPORTED_VALUE`.

## Journal Record

`{ Path, Name, Before, After, Status, StartedUtc, [Adopted] }`, `Status ∈ Pending | Applied | Restoring | Restored`.

## Operations

| Operation | Contract |
| :--- | :--- |
| Audit / DryRun / History | Read-only. Prints impact, scope, risk, current value, backup status, pin state, and the would-be result. |
| Interactive Menu (`-Menu` or 0-arg TTY) | Read-only dashboard (`lib/Menu.ps1`, lazy-loaded). Zero writes when browsing/quitting; delegates every write to existing v2 transaction/batch/guard functions with typed confirmation. Redirected stdin with no args falls back to Audit. |
| Apply | Live = target → `Unchanged`. Live ≠ prior journal `After` while `Applied` → `CONFLICT`. Otherwise journal, write, verify → `Applied`. |
| Undo | Requires a journal record. Live ≠ `After` → `CONFLICT`. Writes `Before`, verifies → `Restored`. Pinned items warn but proceed. |
| Batch Apply / Undo | Items filtered by profile risk (Minimal = Low, Balanced = Low + Medium, Advanced = all) and optional module. Preview classifies each item as Change, Unchanged, Kept (journal `Restored`, Apply only), NeedsAdmin, Pinned (Undo only), Conflict or Error; one confirmation `Apply-<Profile>` / `Undo-<Profile>`; then per-item lock, live re-read (`CONFLICT` if changed since preview) and transaction. Any Error or failed item → `INCOMPLETE`. |
| Interrupted | A `Pending`/`Restoring` record found at start → `INTERRUPTED`; Undo reconciles. |
| Forget | Deletes the journal record only; live value untouched. |
| Adopt | Live = target and no record → journal with `Before` = catalog `Default`, else `Absent` for `\Policies\` paths, else the current value. |
| Reassert (guard) | `Applied` record and live ≠ target → write target, keep `Before`. Record `After` ≠ catalog target → `CONFLICT`. |

## Catalog Resources

- **Registry policies:** DWord 0/1/2 only, under `HKLM:\SOFTWARE`, `HKLM:\SYSTEM` or `HKCU:\SOFTWARE`, never under Defender, BitLocker, EdgeUpdate, `\Services\` or `\FCKWIN\`. Risk: HKCU Low, HKLM Medium, Windows Update/OneDrive High.
- **Services (`svc_*`):** names in both `config/services-tasks.json` and `lib/Services.ps1`, installed on the machine. `Default` = config `originalStartType`.
- **User service templates (`usvc_*`):** template key `Start` DWORD → 4; `Default` = config `originalStart`. Effective at next sign-in.
- **Scheduled tasks (`task_*`):** config `path` + `pattern` expanded to concrete tasks; Sqm-Tasks, SdbinstMergeDbTask and `\WindowsAI\*` excluded; absent or unreadable folders skipped. `Default` = `Enabled`.
- **Packages:** current-user AppX removal, one package at a time, no Undo.

## Exit Codes

`0` success; `1` refused or failed, with `CODE - reason` on stderr; `2` invalid arguments.

## Error Codes

- **Transaction:** `CONFLICT`, `INTERRUPTED`, `BAD_JOURNAL`, `VERIFY_FAILED`, `READ_FAILED`, `BACKUP_FAILED`, `UNSUPPORTED_VALUE`, `INVALID_HIVE`.
- **Writers:** `SERVICE_WRITE_FAILED`, `TASK_WRITE_FAILED`.
- **Selection and modes:** `INVALID_MODE`, `INVALID_SELECTION`, `SELECTION_REQUIRED`, `INVALID_PROFILE`, `INVALID_PACKAGE_MODE`, `UNKNOWN_ACTION`, `UNKNOWN_MODULE`, `PACKAGE_NOT_AVAILABLE`, `CANCELLED`.
- **Environment and privilege:** `ADMIN_REQUIRED`, `SYSTEM_BLOCKED`, `WOW64_BLOCKED`, `BUSY`, `LOCK_SQUATTED`, `UNSAFE_ACL`, `INVALID_SOURCE`.
- **Watchdogs:** `ACTIVE_WATCHDOG`, `WATCHDOG_UNKNOWN`, `PAUSE_FIRST`, `UNKNOWN_TASK`, `TASK_BUSY`, `TASK_CHANGED`, `INCOMPLETE`.
- **Catalog:** `INVALID_ACTION`, `INCOMPLETE_CATALOG`, `POL_PARSE`.
