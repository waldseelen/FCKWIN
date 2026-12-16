# MEMORY.md

Durable, non-obvious traps. Traps, not turns.

- **tr-TR case folding fails open.** Under tr-TR, case-insensitive `-match`, `-replace` and `-like` fold `I` to dotless `ı`, so `[A-Z]` stops matching `I`. This silently rejected `-Module AI`, let a blocklist regex miss paths, and turned `Improvement` into `_mprovement` in generated ids. Use the ordinal/case-sensitive forms listed in `CLAUDE.md`.
- **`return ,$array` + `foreach` hides items.** Piping the result of a function that returns `,$array` directly into `foreach` iterates once over the wrapper. Assign to a variable first (`$entries = Get-...; foreach ($e in $entries)`).
- **`Get-Acl -LiteralPath` fails on registry paths in PS 5.1.** Use `(Get-Item -LiteralPath $key).GetAccessControl()`.
- **Native stderr throws under `ErrorActionPreference = 'Stop'` in PS 5.1.** CLI tests that spawn `powershell.exe` set it to `Continue` around the call.
- **`HKCU\Software\Policies` is read-only for a standard token** even though it is under HKCU. Such items carry `NeedsAdmin`; the user guard logs `NEEDS-ELEVATION` instead of writing.
- **Journal key is `SHA-256(Path|Name)`, not the action id.** Ids can be renamed freely; changing an item's `Path` or `Name` orphans its journal record. Service items and user-template items both use `...\Services\<name>|Start`, so the same service must never appear in both catalogs (tested).
- **Scheduled task items use a synthetic `Path`** (`...\Schedule\TaskCache\Tree\<folder>`) only as a journal key; reads and writes go through the Task Scheduler COM API via `TaskPath`/`Task`.
- **Per-user service templates (Type 96) reject `sc.exe config`.** Their durable switch is the template key's `Start` DWORD; the change applies at the next sign-in.
- **Tasks registered by an admin cannot be started by a standard user** (`Start-ScheduledTask` → access denied), so `GuardUser` can only be verified by signing out and in.
- **`Registry.pol` can re-pin values.** A value also present in `C:\Windows\System32\GroupPolicy\*\Registry.pol` is rewritten on policy refresh, so Undo of it may not last; Audit marks it `Pinned`.
