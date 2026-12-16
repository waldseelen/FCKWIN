# FCKWIN — Conflict & Risk Report (Windows 11 24H2–26H2)

> [!WARNING]
> **Legacy v1 design reference.** This document describes the v1 engine (bulk Apply/Undo, SYSTEM Watchdog, ACL locks, `--now`, `--unlock-edge`, `--install-watchdog`) that the current entry point no longer runs. For current behavior, CLI and safety model, see [`README.md`](README.md). Do not treat claims here as "safe" or "reversible" without code and test evidence.


> **Purpose:** Hard engineering guardrails derived from live-code audits of 22 reference repositories (including ReviOS `revert.yml`, AtlasOS `Invoke-ServicesPhase.ps1`, AveYo `Edge_Removal.bat`, RemoveWindowsAI, and Privacy.sexy-Revamped). Any tweak listed in the **Hard Blacklist** is strictly forbidden in FCKWIN.

---

## 1. Non-Negotiable Protection Boundaries

### 1.1 Kernel Anti-Cheat Safety (Riot Vanguard, Easy Anti-Cheat, BattlEye)
| Subsystem / Invariant | Why It Must Stay Untouched | Proven Failure Evidence |
|---|---|---|
| **Control Flow Guard (CFG) & CPU Mitigations** | Riot Vanguard validates CFG and kernel mitigations; disabling CFG breaks Valorant/LoL launch. | Atlas `Mitigations.ps1` had to add per-binary CFG exceptions for `vgc.exe`/`valorant.exe`; ReviOS `revert.yml` completely reverted `ProcessMitigationOptions` and `FeatureSettingsOverride*`. |
| **`VulnerableDriverBlocklistEnable = 1`** | EAC enforces Microsoft's Vulnerable Driver Blocklist; setting it to `0` blocks game launch and exposes BYOVD kernel attacks. | ReviOS `revert.yml:44-49` explicitly documents `VulnerableDriverBlocklistEnable = 0` breaks EAC (*THE FINALS*). |
| **TPM 2.0 / Secure Boot / VBS / HVCI** | Vanguard on Windows 11 enforces TPM 2.0 + Secure Boot; Vanguard/FACEIT increasingly require HVCI/VBS. | `TairikuOokami/Windows` disables `hypervisorlaunchtype`, VBS, and HVCI globally, breaking anti-cheat and WSL2. FCKWIN never modifies BCD or `DeviceGuard`. |
| **Core & Anti-Cheat Services / Drivers** | Never touch `vgc`, `vgk`, `EasyAntiCheat*`, `BEService`, `GameInput`, `CryptSvc`, `Wintrust`, `bam`, `Beep`, `DPS`, `Ndu`, `GraphicsPerfSvc`, `EventSystem`, `SENS`, `W32Time`, `Dhcp`. | Modern Atlas (`Invoke-ServicesPhase.ps1`) abandoned generic service disabling; ReviOS `revert.yml` reverted `bam`, `Beep`, `DPS`, `Ndu`, `GraphicsPerfSvc`. |
| **Defender Real-Time Protection (`WinDefend`)** | Stripping Defender via CBS/CAB breaks Windows Security, Smart App Control, and servicing health. | FCKWIN disables only Defender **cloud/sample telemetry** (`MAPSReporting=0`, `SubmitSamplesConsent=2`, `DisableCoreService1DSTelemetry`), keeping RTP and anti-cheat compatibility intact. |

### 1.2 Microsoft Store Preservation
- **Protected Services:** `AppXSvc`, `StateRepository`, `ClipSVC`, `LicenseManager`, `CryptSvc`, `InstallService`, `AppReadiness`.
- **Protected Packages (Never in Blacklist):**
  - `Microsoft.WindowsStore`, `Microsoft.DesktopAppInstaller` (WinGet), `Microsoft.StorePurchaseApp`, `Microsoft.SecHealthUI`
  - Frameworks: `Microsoft.VCLibs.*`, `Microsoft.UI.Xaml.*`, `Microsoft.WindowsAppRuntime.*`, `Microsoft.NET.Native.*`
  - Media Codecs: `HEIFImageExtension`, `HEVCVideoExtension`, `VP9VideoExtensions`, `WebMediaExtensions`, `WebpImageExtension`, `RawImageExtension`, `AV1VideoExtension`
  - Core Utilities: `WindowsTerminal`, `WindowsCalculator`, `ScreenSketch`, `WindowsNotepad`, `Paint`, `Windows.Photos`, `WindowsCamera`
- **Forbidden Registry Keys:**
  - `AuthRoot\DisableRootAutoUpdate = 1` — breaks Microsoft Store TLS/certificate validation (ReviOS `revert.yml:93-97`).
  - `NoAutoUpdate = 1` / `DisableWindowsUpdateAccess = 1` — breaks Store app downloads and MSIX dependency resolution.
- **Safe Store Control:** Set `HKLM\SOFTWARE\Policies\Microsoft\WindowsStore\AutoDownload = 2` (stops background auto-downloads/promos while keeping manual Store installs 100% functional).

### 1.3 Windows Update & Servicing Health (`0x800F0922` Prevention)
- **Protected Services:** `wuauserv`, `UsoSvc`, `WaaSMedicSvc`, `BITS`, `TrustedInstaller`, `DoSvc` (limit P2P via `DODownloadMode = 0` instead of killing `DoSvc`).
- **Critical `EndOfLife` Invariant:** Writing `HKLM\...\AppxAllUserStore\EndOfLife\<SID>\<Pkg>` is a valid temporary step to remove stubborn Inbox AppX packages, **but leaving `EndOfLife` keys behind breaks Windows 11 24H2/25H2 Cumulative Updates (`0x800F0922`)**. FCKWIN must **always** delete any `EndOfLife` keys it creates inside a `finally` block.
- **No Forged CBS `.cab` Packages:** `RemoveWindowsAI`'s `ZoicwareRemoveWindowsAI.cab` injects a dummy root cert key (`8A334AA8052DD244...`) and spoofed super-versioned `31bf3856ad364e35` assemblies. While auditable, this risks `InstallPending` loops, `DISM /RestoreHealth` failures, and 24H2→25H2→26H2 upgrade rollbacks. FCKWIN uses Policy + `Deprovisioned` + `Disable-WindowsOptionalFeature Recall` + Watchdog instead.
- **Recovery Escape Hatch:** `fckwin.bat --unlock-edge` cleanly removes `Microsoft\Edge` ACL locks, `EdgeUpdateDev\CdpNames`, `EndOfLife` keys, and IFEO redirectors if a major Feature Update ever stalls.

### 1.4 WebView2 Preservation (Default-On)
- PowerToys, Windows Terminal/Store dialogs, and modern installers depend on Edge WebView2 (`{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}`).
- When `removeWebView2: false` (default):
  - Never kill `msedgewebview2.exe`.
  - Never delete `Program Files (x86)\Microsoft\EdgeCore\<active_wv2_ver>` or lock `EdgeCore` with ACLs.
  - Preserve `EdgeUpdate` binaries/services and `EdgeUpdate\Clients\{F3017226-...}`.
  - Only clean `EdgeCore` subfolders whose version does not match active WebView2 (and skip entirely if version lookup fails).

---

## 2. Live-Code Bugs & Cross-Repo Conflicts Discovered

| Repo / Pair | Conflict or Live-Code Bug Found | FCKWIN Mitigation |
|---|---|---|
| `edge-complete-remover` (`edge_block.ps1`) | (1) `Get-ChildItem -Recurse` fails to lock the root `Microsoft\Edge` folder; (2) `Deny TakeOwnership,ChangePermissions` on `S-1-5-32-544` (Administrators) overrides Admin Allow ACEs; (3) deletes/locks `EdgeCore`, breaking WebView2. | Lock **only** `Microsoft\Edge` (including root), keep `Administrators` `FullControl`, apply `Deny Write/Modify` only to `SYSTEM` & `TrustedInstaller`. |
| `Remove-MS-Edge` (`Edge.bat`) | Leaves `EndOfLife` AppX keys behind, deletes `System32\MicrosoftEdge*` via `takeown`/`rd` (SFC corruption), and directly edits SQLite `StateRepository-Machine.srd` (DB corruption risk on 24H2+). | Never touch `StateRepository-Machine.srd` or `System32\MicrosoftEdge*`; use DISM `set-nonremovableapppolicy` + clean `EndOfLife` teardown. |
| `RemoveWindowsAI` (`RemoveWindowsAi.ps1`) | `Documentation.md` claims `EndOfLife` keys are cleaned up, but lines 1725–1730 comment out that cleanup! Also hardcodes `ControlSet001` and has no revert for CBS/Recall/WellKnownContracts deletions. | Always clean `EndOfLife` in `finally`; use `CurrentControlSet`; prefer Policy + `Disable-WindowsOptionalFeature` + `WSAIFabricSvc=Manual` for clean `-Undo`. |
| `OpenWebSearch` vs `MSEdgeRedirect` | Both hook `IFEO\msedge.exe`; `MSEdgeRedirect` explicitly deletes `OpenWebSearch`'s `msedge.exe\0` subkey. | Use only `OpenWebSearch` (zero-RAM pure script, no compiled AutoIt binary) stored inside ACL-locked `C:\ProgramData\FCKWIN\bin\`. |
| `Bloatynosy` vs `Flyoobe` (`ClickToDo`) | `Flyoobe` writes dead `HKCU\Software\Microsoft\Windows\Shell\ClickToDo\DisableClickToDo`; `Bloatynosy` confirms Windows only reads `Policies\Microsoft\Windows\WindowsAI\DisableClickToDo`. | Write exclusively to `HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsAI\DisableClickToDo = 1`. |
| `Optimizer` (`OptimizeHelper.cs`) | Fallback bug writes `EnableOfficeTelemetry*` instead of `Disable*` when script files are missing. | Embed Office telemetry registry keys & task names declaratively in `config/policies.json` and `config/services-tasks.json`. |
| `Xbox` Removal vs `GameBar` / `Anti-Cheat` | Removing `XboxGamingOverlay` without suppressing `ms-gamebar` triggers "You'll need a new app to open this ms-gamebar link" popups; `SvcHostSplitDisable` breaks `XboxGipSvc`. | When `apps.xbox: true`, register the benign `ms-gamebar` protocol no-op stub and leave `SvcHostSplitThresholdInKB` untouched. |
| `Privacy.sexy-Revamped` Hosts `[strict]` | Blocking `settings-win.data.microsoft.com`, `*.msedge.net`, `*.azureedge.net`, `arc.msn.com`, or `login.live.com` breaks Store, WU flighting, and MS auth. | Opt-in `hostsBlocking` (`false` by default) uses **only** the ~30 verified `[standard]` telemetry/WER domains. |

---

## 3. Hard Blacklist (Strictly Forbidden Tweaks)

1. **Disabling Windows Defender RTP or stripping Defender via CBS/CAB** (`Z-Atlas-NoDefender`, `Microsoft Defender Disable.bat`).
2. **Disabling CPU/Process Mitigations or Vulnerable Driver Blocklist** (`Mitigations.ps1`, `FeatureSettingsOverride=3`, `VulnerableDriverBlocklistEnable=0`, `Set-ProcessMitigation -Disable CFG`).
3. **Modifying BCD Boot / Kernel Security Flags** (`hypervisorlaunchtype off`, `recoveryenabled no`, `disabledynamictick yes`, `testsigning on`).
4. **Hard-Killing Windows Update or Store Stack** (`wuauserv`/`UsoSvc`/`WaaSMedicSvc`/`BITS`/`AppXSvc`/`ClipSVC`/`LicenseManager`/`CryptSvc` = `Disabled`, `DisableWindowsUpdateAccess=1`, `FlightSettingsMaxPauseDays=356000`).
5. **Direct Binary Deletion of OS Files (`takeown` + `del`)** (`smartscreen.exe`, `CompatTelRunner.exe`, `MpAzSubmit.dll`, `System32\MicrosoftEdge*`, `WinSxS` payloads, `Client.CBS` executables).
6. **Direct Database or Servicing Hive Surgery** (`StateRepository-Machine.srd` SQLite edits, `HKLM\COMPONENTS\DerivedData\Components` deletions, forged root-cert `.cab` packages).
7. **Bulk Catastrophic Service Disables** (`TairikuOokami/Windows` 84-service nuke: `Dhcp`, `AppReadiness`, `amdpsp`, `BDESVC`, `W32Time`, `Spooler`, `bthserv`, `WbioSrvc`, `cbdhsvc`, `FontCache`, `SysMain`, `bam`, `Ndu`, `DPS`).
8. **Destructive Bulk Registry Key Deletes** (`reg delete HKCU\...\Policies /f`, `Run /f`, `StartupApproved /f`, `AuthRoot\DisableRootAutoUpdate=1`, `SvcHostSplitThresholdInKB` hacks).
9. **Unprotected `SYSTEM` Scheduled Task Scripts** (running a `SYSTEM` Watchdog from a user-writable directory such as `%USERPROFILE%` or Desktop — privilege escalation vulnerability).
