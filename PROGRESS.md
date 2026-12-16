## Current Gate Status (2026-12-16)

- `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Run.ps1`: **PASS** exit 0; `Transactions: 22 groups passed`, `Catalog: 64 registry + 58 service + 35 task + 7 user-template actions`, `Pinned by local Group Policy: 38 of 164`, `All tests passed (16 CLI cases)`.
- `fckwin.bat -Apply -Profile Advanced -DryRun` (unelevated, live machine): **PASS** exit 0; `will change 0`, `skipped: undone by you 2` (Spooler, WSearch), `needs admin 2`, `conflict 0`, `error 0`.
- Mutation check: removing `'Task'` from `Assert-FckValue` makes `tests\Transactions.Tests.ps1` fail with `UNSUPPORTED_VALUE - Task`.

## 2026-12-16 — Tasks, templates, batch mode, wider catalog, brand, docs

- **Touched areas**
  - `lib/Tasks.ps1`: new resource. Scheduled-task enabled state is journaled through Task Scheduler COM, with config patterns expanded to concrete tasks and protected tasks excluded.
  - `lib/Services.ps1 › Get-FckTemplateServiceActions`: per-user service templates (Type 96) are journaled as their template `Start` DWORD.
  - `lib/Batch.ps1`: profile batch with one confirmation (delegated to Sonnet 5.5 medium, reviewed). Fixed on review: batch Apply now keeps values whose journal status is `Restored`, so it no longer re-disables Spooler and WSearch.
  - `config/policies.json`, `lib/Plan.ps1`: 30 new registry actions covering telemetry, ads, Widgets, Windows AI and Edge sidebar/shopping (delegated to Sonnet 5.5 medium, reviewed).
  - `lib/Common.ps1`: removed the dead v1 mutex.
  - `assets/`: icon, banner and console ASCII banner (designed by Gemini 4 Neon); the ASCII banner prints on Audit and `-Menu`.
  - Canonical docs: `AGENT.md`, `CLAUDE.md`, `ARCHITECTURE.md`, `SPEC.md`, `MEMORY.md`, `PROGRESS.md`; `README.md` rewritten.
  - tr-TR fix: generated ids used `-replace`, which turned `I` into `_`; they now use `-creplace`.
- **Evidence (elevated, user-approved)**
  - Spooler and WSearch were undone and started: `StartType=Automatic Status=Running`.
  - 35 scheduled tasks adopted.
  - `task_Maps_MapsToastTask` round trip: Undo set it to Ready, Apply set it to Disabled, and a second Apply returned `Unchanged`.
  - Guard reinstalled with task support: GuardMachine result 0, `DONE reasserted=0 failed=0`.
- **Remaining gaps**
  - The elevated step was postponed because the user was away from the machine: Adopt of the 28 new HKLM values and 7 `usvc_*` templates, Apply of `ads_spotlight_features_user` and `ads_third_party_sugg_user`, and reinstalling the guard so the installed copy includes batch mode, templates and the 30 new actions. Script: run `fckwin.bat -Adopt`, then `-Apply -Action <id>` for each, then `-InstallGuard`, all elevated.
  - `GuardUser` has not been verified at a real sign-in: a standard user cannot start the admin-registered task, and its last result is `0x41303` (not yet run).
  - `ads_spotlight_welcome` (pre-existing) writes a per-user policy under HKLM and probably has no effect.
  - `ads_bing_search_cu` and `tel_siuf_period` are widely used but have no ADMX source.
  - Legacy `modules/*` Invoke/Undo code is unreachable from v2 but still holds unmigrated features (Edge purge, WebView2 install, hosts, firewall rules). Do not delete it until those features are migrated or dropped.
  - Not tested on Windows 10, on other Windows 11 builds or editions, or on managed machines.
