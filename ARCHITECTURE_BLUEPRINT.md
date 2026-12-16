# FCKWIN — Architecture Blueprint

> [!WARNING]
> **Legacy v1 design reference.** This document describes the v1 engine (bulk Apply/Undo, SYSTEM Watchdog, ACL locks, `--now`, `--unlock-edge`, `--install-watchdog`) that the current entry point no longer runs. For current behavior, CLI and safety model, see [`README.md`](README.md). Do not treat claims here as "safe" or "reversible" without code and test evidence.


> **Mission:** A portable, 100% transparent, idempotent, reversible, self-healing Windows 10/11 (24H2–26H2) anti-bloat and anti-telemetry engine built on **Windows PowerShell 5.1 + Declarative JSON + `SYSTEM` Watchdog**, with zero compiled binaries and zero external runtime dependencies.

---

## 1. Repository & Runtime Layout

Every source file is capped at **≤ 400 lines** for auditability and surgical maintenance.

```text
FCKWIN/
├── fckwin.bat                      # Admin elevation + forced Windows PowerShell 5.1 launcher + arg passthrough
├── fckwin.ps1                      # Dual-mode CLI orchestrator (interactive menu OR headless flags)
├── config/
│   ├── profile.json                # User toggles (enabled modules, sub-options, WU deferral, Watchdog schedule)
│   ├── policies.json               # Declarative HKLM/HKCU/gpedit policies with OriginalValue & undo semantics
│   ├── apps-blacklist.json         # Categorized Appx/Provisioned blacklist + protected allowlist guard
│   ├── services-tasks.json         # Services (with OriginalType guard) & Scheduled Tasks to disable/revert
│   └── hosts-telemetry.json        # Opt-in [standard] telemetry/WER domains (disabled by default)
├── lib/
│   ├── Common.ps1                  # Logging, OS/Build detection, Mutex lock, UTF-8 no-BOM writer, safe helpers
│   ├── PolicyEngine.ps1            # Dual-write HKLM/HKCU + in-memory C# Registry.pol/gpt.ini + Default User NTUSER.DAT
│   └── Backup.ps1                  # Pre-apply .reg export, JSON service/task state snapshot, optional Restore Point
├── modules/
│   ├── Edge.ps1                    # RegionPolicy JSON + Uninstall (WV2-safe) + Policy + Fixed ACL lock + OpenWebSearch + Unlock
│   ├── AI.ps1                      # Copilot, Recall, Click to Do, Paint/Notepad AI, Gaming Copilot, WSAIFabricSvc=Manual
│   ├── OneDrive.ps1                # Uninstall + Cloud-safe Shell Folder localization + CLSID + DisableFileSync Policy
│   ├── Appx.ps1                    # Deprovision-first categorized Appx purge + UScheduler blockers + Store AutoDownload=2
│   ├── AdsAndUI.ps1                # ContentDeliveryManager, SCOOBE, Spotlight, Start Bing + Default User persistence
│   ├── Telemetry.ps1               # DiagTrack/dmwappush/WerSvc, Tasks, Office 15/16 Telemetry, Defender Cloud/AI, opt-in Hosts
│   ├── WindowsUpdate.ps1           # TargetReleaseVersion pin, 365d Feature deferral, AUOptions=2, NoAutoReboot, NoDrivers, NoMU
│   └── Watchdog.ps1                # Deploys to ACL-locked C:\ProgramData\FCKWIN + registers SYSTEM Task (03:00 + Event 19/20)
├── backups/                        # Auto-created on first Apply (.reg + state-snapshot.json)
└── logs/                           # Auto-created (fckwin.log — drift & action audit trail)
```

---

## 2. Execution Pipeline & Runtime Invariants

### 2.1 Launcher (`fckwin.bat`) & PowerShell 5.1 Enforcement
- **Why PS 5.1 (`%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`):** Native `Appx`, `DISM`, WinRT interop, and `Add-Type` `CompilerParameters` work out-of-the-box on every Windows 10/11 machine without installing PowerShell 7.
- **PS 5.1 Compatibility Invariants (enforced in `lib/Common.ps1`):**
  1. Never use `Set-Content -Encoding UTF8` (writes BOM in PS 5.1); always write JSON/hosts/config via `[System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))`.
  2. Never use `Set-Service -StartupType AutomaticDelayedStart` (PS 7 only); fall back to `sc.exe config <Name> start= delayed-auto`.
  3. Set `$ProgressPreference = 'SilentlyContinue'` to avoid PS 5.1 progress-bar performance stalls.
- **Admin Elevation:** `fckwin.bat` checks `net session >nul 2>&1`; if non-admin, relaunches itself elevated via PowerShell `Start-Process -Verb RunAs` preserving all CLI arguments.

### 2.2 Dual-Mode CLI (`fckwin.ps1`)
- **No arguments (double-click `fckwin.bat`):** Launches a clean, numbered interactive CLI menu:
  - Toggle any module or Appx category (`profile.json` saved immediately).
  - `[A] Audit` — Read-only drift report across all enabled modules (zero system writes).
  - `[D] DryRun` — Full simulation (`-DryRun`) showing every exact key, service, task, Appx, and ACL action without modifying anything.
  - `[P] Apply` — Pre-flight backup -> execute enabled modules -> verify.
  - `[N] Run Now (Silent Drift Check)` — On-demand cleanup before shutdown.
  - `[U] Undo` — Roll back all modules or a single named module.
  - `[E] Unlock Edge` — Emergency WU `0x800F0922` escape hatch (clears ACLs, `EndOfLife`, `CdpNames`, IFEO).
  - `[W] Install / Remove Watchdog` — Deploys or removes the `SYSTEM` self-healing task.
- **Headless CLI flags:**
  - `fckwin.bat --audit`
  - `fckwin.bat --dryrun`
  - `fckwin.bat --apply` (optional `--silent`, `--module Edge,AI`)
  - `fckwin.bat --now` (alias for `--apply --silent`)
  - `fckwin.bat --undo` (optional `--module Edge`)
  - `fckwin.bat --unlock-edge`
  - `fckwin.bat --install-watchdog` / `--remove-watchdog`

### 2.3 Named Mutex & Concurrency Safety
- `lib/Common.ps1` acquires `Global\FCKWIN_Engine_Lock` (`System.Threading.Mutex`) before any mutating run so a scheduled Watchdog run (`03:00` or `Event ID 19/20`) and a manual `--now` invocation can never collide.

---

## 3. Standard Module Contract

Every file in `modules/*.ps1` MUST implement three idempotent functions with identical signatures:

```powershell
function Test-<Module> {
    param([Parameter(Mandatory)]$Context)
    # Read-only. Returns PSCustomObject:
    # @{ Module = '<Name>'; DriftCount = <int>; Items = @(<string descriptions>) }
}

function Invoke-<Module> {
    param(
        [Parameter(Mandatory)]$Context,
        [switch]$DryRun
    )
    # Idempotent. Applies only drifted items; logs every planned action when -DryRun is set.
    # Returns @{ Module = '<Name>'; Applied = <int>; Skipped = <int>; Errors = @() }
}

function Undo-<Module> {
    param(
        [Parameter(Mandatory)]$Context,
        [switch]$DryRun
    )
    # Reverses module changes using policies.json OriginalValue + backups/state-snapshot.json.
}
```

- **`$Context` Object (immutable per run):** Contains `RootDir`, `Profile`, `Policies`, `AppsBlacklist`, `ServicesTasks`, `OsBuild`, `DisplayVersion`, `HasGpedit`, `BackupDir`, `LogFile`, and `Silent`.

---

## 4. Declarative JSON Schemas (`config/`)

### 4.1 `config/profile.json`
```json
{
  "schemaVersion": 1,
  "backup": {
    "createRestorePoint": false,
    "exportRegistryBeforeApply": true
  },
  "modules": {
    "edge": {
      "enabled": true,
      "removeWebView2": false,
      "folderLock": true,
      "openWebSearchRedirect": true,
      "patchRegionPolicyJson": true
    },
    "ai": {
      "enabled": true,
      "disableRecallFeature": true,
      "disablePaintNotepadAI": true,
      "disableGamingCopilot": true
    },
    "oneDrive": {
      "enabled": true,
      "localizeShellFolders": true
    },
    "appx": {
      "enabled": true,
      "disableStoreAutoDownload": true,
      "categories": {
        "xbox": true,
        "office": true,
        "ai": true,
        "widgets": true,
        "comms": true,
        "mediaBloat": true,
        "bingConsumer": true,
        "oemPromos": true
      }
    },
    "adsAndUI": {
      "enabled": true,
      "applyToDefaultUser": true
    },
    "telemetry": {
      "enabled": true,
      "disableOfficeTelemetry": true,
      "disableDefenderCloudTelemetry": true,
      "hostsBlocking": false
    },
    "windowsUpdate": {
      "enabled": true,
      "pinFeatureRelease": true,
      "deferFeatureDays": 365,
      "disableOtherMsProducts": true,
      "excludeDrivers": true,
      "noAutoReboot": true
    },
    "watchdog": {
      "enabled": true,
      "dailyTime": "03:00",
      "onWindowsUpdateEvent": true
    }
  }
}
```

### 4.2 `config/policies.json` (WinUtil + Sophia Hybrid Schema)
```json
{
  "entries": [
    {
      "id": "edge_no_chromium_wu",
      "module": "edge",
      "scope": "Machine",
      "path": "HKLM:\\SOFTWARE\\Policies\\Microsoft\\EdgeUpdate",
      "name": "DoNotUpdateToEdgeWithChromium",
      "type": "DWord",
      "value": 1,
      "originalValue": "<RemoveEntry>",
      "gpeditSync": true
    }
  ]
}
```
- `originalValue: "<RemoveEntry>"` deletes the value on `-Undo` without creating empty keys; numeric/string values restore exact OS defaults.
- `gpeditSync: true` writes both live Registry AND `Machine\Registry.pol` / `User\Registry.pol` + `gpt.ini` (when `gpedit.msc` is present).

### 4.3 `config/apps-blacklist.json`
- Two top-level sections:
  - `protected`: Hard-coded allowlist (`Microsoft.WindowsStore`, `DesktopAppInstaller`, `VCLibs`, `UI.Xaml`, `WindowsAppRuntime`, `SecHealthUI`, codecs, Calculator, Terminal, Notepad, Paint, Snipping Tool). The `Appx` engine **refuses** to remove any package matching `protected`, even if manually added to a category.
  - `categories`: Map of category name -> array of package name patterns.

---

## 5. Key Engine Subsystems (`lib/`)

### 5.1 `lib/PolicyEngine.ps1`
1. **Live Registry + `gpedit.msc` Dual-Write:** Uses an in-memory C# `RegistryPolicy` parser/writer (modeled after `Sophia-Script`) to atomically update `%SystemRoot%\System32\GroupPolicy\{Machine,User}\Registry.pol` (`.tmp` + move) and increment `gpt.ini` version words + CSE GUIDs when `gpedit.msc` exists. Skips `.pol` gracefully on Windows Home.
2. **Default User (`NTUSER.DAT`) Patcher:** Mounts `C:\Users\Default\NTUSER.DAT` at `HKU\FCKWIN_Default_<Guid>`, writes HKCU-scoped Ads/SCOOBE/OneDrive-Run keys, triggers `[GC]::Collect(); [GC]::WaitForPendingFinalizers()`, and strictly executes `reg unload` inside `finally`.

### 5.2 `lib/Backup.ps1`
- On first `Apply` (when `backups/baseline-state.json` does not exist):
  1. Exports touched Registry trees via `reg.exe export` to `backups/reg/`.
  2. Captures current `StartType` of every service in `services-tasks.json` and current `State` of every scheduled task into `backups/baseline-state.json` (enables WinUtil-style `KeepServiceStartup` guard).
  3. Optionally creates a System Restore Point (`Checkpoint-Computer -Description "FCKWIN Pre-Apply"`) if `profile.backup.createRestorePoint` is `true`.

### 5.3 `modules/Watchdog.ps1` (Security-Hardened `SYSTEM` Deployment)
- **Privilege Escalation Prevention (Winhance pattern):** Never points a `SYSTEM` Scheduled Task at a user-writable folder (Desktop/Downloads/Documents). Instead, `Install-Watchdog`:
  1. Copies `fckwin.ps1`, `config/`, `lib/`, and `modules/` to `C:\ProgramData\FCKWIN\`.
  2. Locks `C:\ProgramData\FCKWIN\` ACLs: `SYSTEM` (`FullControl`), `Administrators` (`FullControl`), `Users` (`ReadAndExecute` only), inheritance disabled.
  3. Registers task `\FCKWIN\SelfHeal` running as `NT AUTHORITY\SYSTEM` (`Highest`), battery-friendly (`DisallowStartIfOnBatteries = $false`, `StartWhenAvailable = $true`) with **two triggers**:
     - **Daily Trigger:** `03:00` local time.
     - **Event Trigger (Subscription):** `<QueryList><Query Id="0" Path="System"><Select Path="System">*[System[Provider[@Name='Microsoft-Windows-WindowsUpdateClient'] and (EventID=19 or EventID=20)]]</Select></Query></QueryList>`.
  4. Action: `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:\ProgramData\FCKWIN\fckwin.ps1" -Apply -Silent`.
  5. **Drift-Only Logging:** If `Test-*` reports `DriftCount == 0` across all enabled modules, exits cleanly with zero writes; if drift is found, cleans it and appends a concise timestamped entry to `C:\ProgramData\FCKWIN\logs\fckwin.log`.
