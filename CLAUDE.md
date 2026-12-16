# CLAUDE.md

Binding instructions for agents working on FCKWIN.

## 0. Read Order

`CLAUDE.md` → `ARCHITECTURE.md` → `SPEC.md` → `MEMORY.md` → `PROGRESS.md` → `README.md`.

## 1. Runtime Contract

- Target runtime is **Windows PowerShell 5.1** (`powershell.exe`), not PowerShell 7. Every script runs under `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'`.
- Assume a non-English culture (tr-TR is the reference machine). Never use culture-sensitive case-insensitive matching on identifiers: use `-cmatch`, `-ceq`, `-clike`, `-creplace`, `[StringComparison]::OrdinalIgnoreCase`, or `[regex]` with `IgnoreCase, CultureInvariant`.
- Errors are raised only through `Stop-Fck <CODE> <message> [<cause>]` (`lib/Transactions.ps1`). No bare `throw 'text'` in v2 code.
- No source file may exceed 400 lines. `lib/Common.ps1` is legacy and near the cap: do not add to it.

## 2. Safety Invariants (never break)

1. Every write goes through `Invoke-FckTransaction` (journal → write → read-back verify). No direct registry, service or task writes from CLI code.
2. Write destinations and targets come only from the code catalog (`Get-FckActions`), never from the journal or from user-supplied paths.
3. Undo restores the journaled `Before` value only if the live value still equals the journaled `After`; otherwise `CONFLICT`.
4. Defender, BitLocker, EdgeUpdate, firewall, SmartScreen, UAC, Windows Update delivery and security/update services are never catalog targets.
5. Audit, `-DryRun` and `-History` write nothing (no registry, files, tasks or logs).
6. Real-machine writes (Apply, Undo, Adopt, InstallGuard, RemoveGuard) require explicit user approval and an elevated window the user confirms. Agents never run them silently.

## 3. Verification Gate

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Run.ps1
```

Must exit 0. Any change to the transaction engine needs a test in `tests/Transactions.Tests.ps1` (in-memory registry double). Catalog changes must keep `Journal keys (Path|Name) unique` passing. Record gate output in `PROGRESS.md` before committing.

## 4. Git

Conventional Commits in English. Never `git rm`. Never commit `backups/`, `logs/` or journal exports.
