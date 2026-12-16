# FCKWIN — Technical Audit Matrix (22-Repo Synthesis)

> [!WARNING]
> **Legacy v1 design reference.** This document describes the v1 engine (bulk Apply/Undo, SYSTEM Watchdog, ACL locks, `--now`, `--unlock-edge`, `--install-watchdog`) that the current entry point no longer runs. For current behavior, CLI and safety model, see [`README.md`](README.md). Do not treat claims here as "safe" or "reversible" without code and test evidence.


> **Scope:** Cross-repository synthesis of 22 open-source Windows debloat, privacy, and anti-Microsoft repositories audited across 3 tiers (`tier1-small`, `tier2-medium`, `tier3-large`) for Windows 10/11 (24H2–26H2).
> **Selection Criteria:** Persistence against Cumulative Updates, idempotency, reversibility (`-Undo`), zero external binaries, and zero breakage of Microsoft Store, Windows Update, or kernel Anti-Cheat (Vanguard, EAC, BattlEye).

---

## 1. Summary Winner Matrix (8 Core Domains)

| # | Target Domain | Primary Winner(s) | Secondary / Reference | Rejected / Avoided |
|---|---|---|---|---|
| 1 | **Edge Removal + Lock + Redirect + WU Recovery** | `AveYo/fox` (`Edge_Removal.bat`, `OpenWebSearch.cmd`) + `Remove-MS-Edge` (`Edge.bat` WebView2 version guard) + `unattend-generator` (`MakeEdgeUninstallable.ps1`) + fixed `edge-complete-remover` ACLs | `MSEdgeRedirect` (EEA `DeviceRegion` insight) | `Remove-MS-Edge` SQLite `StateRepository-Machine.srd` edits & `System32\MicrosoftEdge*` deletion; raw `edge_block.ps1` (root-dir & Admin-Deny ACL bugs + locking `EdgeCore`) |
| 2 | **Copilot, Recall & Windows AI** | `RemoveWindowsAI` (policies, Recall optional feature, Paint/Notepad AI, `ISRPS.json`) + `Bloatynosy` (`WinRules.ini` safe `WSAIFabricSvc=Manual` & ClickToDo policy) + `Privacy.sexy-Revamped` (`RemoveMicrosoftCopilotApp=1`) | `ReviOS` (Gaming Copilot WinRT `ActivatableClassId` block) | `RemoveWindowsAI` fake root-cert `.cab` CBS blocker (servicing/upgrade risk), `sc delete WSAIFabricSvc`, deleting `WinSxS`/`Client.CBS` binaries, `HKLM\COMPONENTS` edits |
| 3 | **Provisioned Appx & Bloatware** | `Win11Debloat` (`Apps.json` safe/unsafe split + deprovision-first order) + `tiny11builder` (`UScheduler` `OutlookUpdate`/`DevHomeUpdate` `workCompleted=1`) + `Winhance` (parallel removal) | `AtlasOS` / `ReviOS` (`VCLibs` & Store preservation, `AutoDownload=2`) | Direct `StateRepository` DB edits; removing `Microsoft.WindowsStore`, `DesktopAppInstaller`, `VCLibs`, `UI.Xaml`, `WindowsAppRuntime`, codecs, or `SecHealthUI` |
| 4 | **OneDrive Purge & Shell Recovery** | `that-guy-scott/remove-onedrive` (`Test-CloudOnlyFile`, safe local file move, dual `User Shell Folders` + `Shell Folders` reset, CLSID cleanup, `DisableFileSync` policies) | `tiny11builder` / `Winhance` (`Default\NTUSER.DAT` Run key cleanup) | Blindly deleting `%USERPROFILE%\OneDrive` without checking cloud-only stubs or resetting `Shell Folders` |
| 5 | **Ads, ContentDeliveryManager, SCOOBE, Spotlight, Start Bing** | `Win11Debloat` (`Regfiles/Disable_*.reg`) + `UnattendedWinstall` (`autounattend.xml` CDM/SCOOBE keys) + `Privacy.sexy-Revamped` (24H2 `DisableCloudOptimizedContent`, `HideRecommendedPersonalizedSites`) | `Flyoobe` (rule cross-check) | Global `DisableBackgroundApps` (breaks UWP/notifications) and `DisableRootAutoUpdate=1` (breaks Store certs) |
| 6 | **Telemetry, Services, Scheduled Tasks & Office** | `Privacy.sexy-Revamped` (atomic `revertCode` tasks/services + Defender Cloud/Sample/ECS keys) + `winutil` (`KeepServiceStartup` guard & `<RemoveEntry>` schema) + `optimizer` (Office 15.0/16.0 telemetry keys & tasks) | `ReviOS` / `AtlasOS` (service safety baseline) | `TairikuOokami/Windows` (84-service nuke), `SoftDeleteFiles` on `CompatTelRunner.exe` / `MpAzSubmit.dll`, disabling Defender RTP |
| 7 | **`gpedit.msc` Policy Engine & Default User Persistence** | `Sophia-Script-for-Windows` (in-memory C# `Registry.pol` + `gpt.ini` writer, zero external binaries) + `Win11Debloat` / `Winhance` (GUID-mounted `C:\Users\Default\NTUSER.DAT` with `finally` unload) | `talon` (`IGroupPolicyObject` reference) | External `LGPO.exe` binaries; leaving `NTUSER.DAT` mounted on error |
| 8 | **Post-Update Self-Healing Watchdog & WU Control** | `Winhance` (ACL-locked `ProgramData` folder + `SYSTEM` Scheduled Task) + `AtlasOS` (`TargetReleaseVersion`, `AUOptions=2`, `NoAutoRebootWithLoggedOnUsers`, `ExcludeWUDriversInQualityUpdate`, `DODownloadMode=0`) | `winutil` (`DeferFeatureUpdatesPeriodInDays=365`) + `Sophia` (`AllowMUUpdateService`) | Killing `wuauserv`/`UsoSvc`/`WaaSMedicSvc`, `NoAutoUpdate=1`, `FlightSettingsMaxPauseDays=356000` (2038 hack) |

---

## 2. Detailed Domain Extraction & Selected Techniques

### 2.1 Edge Removal, Persistence Lock, Redirection & WU Recovery
- **Uninstall Pipeline (WebView2-Safe Default):**
  1. Terminate `msedge`, `MicrosoftEdge*`, `MicrosoftEdgeUpdate` (never `msedgewebview2` unless `removeWebView2: true`).
  2. Clear `NoRemove`/`NoModify`/`NoRepair` under `HKLM\SOFTWARE[\WOW6432Node]\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge`.
  3. Run discovered `setup.exe --uninstall --msedge --system-level --verbose-logging --force-uninstall` and uninstall any Edge MSI product codes (`msiexec /X{code} /qn`).
  4. Query active WebView2 version from `EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}` (`pv`); in `Program Files (x86)\Microsoft\EdgeCore\*`, remove only version folders `!= webview2_ver` (skip if unknown). Keep `EdgeUpdate` binaries/services intact when preserving WebView2.
  5. AppX cleanup: `dism /online /set-nonremovableapppolicy /packagefamily:<PFN> /nonremovable:0` -> temporary `EndOfLife` + `Deprovisioned` -> `Remove-AppxProvisionedPackage -Online` -> `Remove-AppxPackage -AllUsers` -> **immediately delete `EndOfLife` keys** (prevents LCU `0x800F0922`).
- **24H2–26H2 Region Policy Patch:**
  - Patch `%SystemRoot%\System32\IntegratedServicesRegionPolicySet.json` (`guid == '{1bca278a-5d11-4acf-ad2f-f9ab6d7f93a6}'` -> `defaultState = "enabled"`). Because CUs overwrite this file, Watchdog re-verifies and re-patches on drift.
- **Persistence Policies (`HKLM\SOFTWARE[\WOW6432Node][\Policies]\Microsoft\EdgeUpdate`):**
  - `DoNotUpdateToEdgeWithChromium = 1`, `InstallDefault = 0`, `UpdaterExperimentationAndConfigurationServiceControl = 0`.
  - Edge UID `{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}`: `Install{uid}=0`, `EdgePreview{uid}=0`, `Update{uid}=2`; disable `on-os-upgrade` / `on-logon*` client commands.
  - **Non-domain bypass** (`fox`): `EdgeUpdateDev\CdpNames` remaps `msedge-stable-win-{x64,x86}[-zdp]` to `msedge-stable-win-arm64[-zdp]`.
- **Fixed ACL Folder Lock (`--unlock-edge` paired):**
  - Lock **only** `C:\Program Files (x86)\Microsoft\Edge` (NOT `EdgeCore` while WebView2 is preserved).
  - Fix both bugs from `edge_block.ps1`: lock the root folder itself, grant `Administrators` (`S-1-5-32-544`) `FullControl` so self-unlock never locks out the operator, and apply explicit `Deny Write/CreateDirectories/Modify` only to `SYSTEM` (`S-1-5-18`) and `TrustedInstaller` (`S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464`).
- **Protocol Redirection (`OpenWebSearch` IFEO):**
  - Zero-RAM pure script: copy `ie_to_edge_stub.exe` into ACL-locked `C:\ProgramData\FCKWIN\bin\`, register `microsoft-edge` & `MSEdgeHTM` `shell\open\command`, attach IFEO `UseFilter=1` subkey `0` (`Debugger = conhost.exe --headless ... OpenWebSearch.cmd`) to redirect URLs to the user's `https\UserChoice` default browser. (Never co-install with `MSEdgeRedirect`.)
- **WU `0x800F0922` Recovery (`--unlock-edge`):**
  - Purge any stale `AppxAllUserStore\EndOfLife\*`, restore inheritance + `TrustedInstaller`/`SYSTEM`/`Admins` ACLs on `Microsoft\Edge`, clear `EdgeUpdateDev\CdpNames` & `Install*`/`Update*`/IFEO blocks, and set `CanContinueWithMissingUpdate=1`.

### 2.2 Copilot, Recall & Windows AI
- **Policy-First Layer (Cleanly Reversible):**
  - **Copilot:** `Policies\Microsoft\Windows\WindowsCopilot\TurnOffWindowsCopilot=1`; `Policies\Microsoft\Windows\WindowsAI\RemoveMicrosoftCopilotApp=1` (24H2/25H2); `Shell\Copilot\IsCopilotAvailable=0`; `Explorer\Advanced\ShowCopilotButton=0`; `Taskband\AuxilliaryPins\{CopilotPWAPin,RecallPin}=0`; Shell Extension block `{CB3B0003-8088-4EDE-8769-8B354AB2FF8C}`; `AppPrivacy\{LetAppsAccessGenerativeAI,LetAppsAccessSystemAIModels}=2`.
  - **Recall & Agentic AI:** `Policies\Microsoft\Windows\WindowsAI`: `AllowRecallEnablement=0`, `DisableAIDataAnalysis=1`, `TurnOffSavingSnapshots=1`, `AllowRecallExport=0`, `DisableSettingsAgent=1`, `DisableAgentConnectors=1`, `DisableAgentWorkspaces=1`, `DisableRemoteAgentConnectors=1`. Run `Disable-WindowsOptionalFeature -Online -FeatureName 'Recall' -Remove -NoRestart` (idempotent check first).
  - **Click to Do:** `Policies\Microsoft\Windows\WindowsAI\DisableClickToDo=1` (avoid dead `Shell\ClickToDo` path).
  - **Paint & Notepad AI:** `Policies\Paint\{DisableImageCreator,DisableCocreator,DisableGenerativeFill,DisableGenerativeErase,DisableRemoveBackground}=1`; `Policies\WindowsNotepad\DisableAIFeatures=1`.
  - **Gaming Copilot:** `HKLM\SOFTWARE\Microsoft\WindowsRuntime\ActivatableClassId\Microsoft.Xbox.GamingAI.Companion.Host.GamingCompanionHostOptions` -> `ActivationType = 0xFFFFFFFF`, `Server = ""`.
  - **Edge AI (if Edge temporarily present):** `Policies\Microsoft\Edge`: `CopilotPageContext=0`, `HubsSidebarEnabled=0`, `ComposeInlineEnabled=0`, `BuiltInAIAPIsEnabled=0`, `AIGenThemesEnabled=0`, `DevToolsGenAiSettings=2`, `GenAILocalFoundationalModelSettings=1`.
- **Service & Appx Layer:**
  - Set `WSAIFabricSvc` `Start = 3` (Manual, `Bloatynosy` pattern — never `sc delete`).
  - Disable Recall scheduled tasks (`\Microsoft\Windows\WindowsAI\Recall\*`) without deleting TaskCache hives.
  - Deprovision + remove AI Appx (`Microsoft.Copilot`, `MicrosoftWindows.Client.AIX`, `MicrosoftWindows.Client.CoPilot`, `Microsoft.Windows.Ai.Copilot.Provider`, `Microsoft.Office.ActionsServer`, `Microsoft.Edge.GameAssist`) — **always cleaning `EndOfLife` keys immediately afterward**.
  - Patch `IntegratedServicesRegionPolicySet.json` (`*CoPilot*` & `*Manage Recall*` -> `disabled`).
  - **Skip** fake-cert `.cab` injection and `WinSxS` binary deletion; Watchdog handles post-CU drift cleanly without risking `DISM /RestoreHealth` or feature upgrades.

### 2.3 Provisioned Appx & Bloatware (`config/apps-blacklist.json`)
- **Execution Invariant:** Always `Remove-AppxProvisionedPackage -Online` **before** `Remove-AppxPackage -AllUsers` (avoids `0x80070002`).
- **OOBE Re-Provision Blockers:** Delete `UScheduler_Oobe\{DevHomeUpdate,OutlookUpdate}`, set `UScheduler\{DevHomeUpdate,OutlookUpdate}\workCompleted = 1`, set `Policies\Microsoft\Teams\DisableInstallation = 1` & `Policies\Microsoft\Windows Mail\PreventRun = 1`.
- **Store Auto-Promo Control:** `HKLM\SOFTWARE\Policies\Microsoft\WindowsStore\AutoDownload = 2` (keeps Store 100% functional for manual installs while stopping automatic bloat/app updates).
- **Categorized Toggleable Blacklist:** `xbox` (`XboxApp`, `GamingApp`, `XboxGameOverlay`, `XboxGamingOverlay`, `XboxIdentityProvider`, `Xbox.TCUI`, `XboxSpeechToTextOverlay` + optional `ms-gamebar` popup stub), `office` (`MicrosoftOfficeHub`, `Office.OneNote`, `Office.Sway`, `OutlookForWindows`, `M365Companions`, `Windows365`, `Todos`, `windowscommunicationsapps`), `ai` (Copilot/AIX/ActionsServer), `widgets` (`Client.WebExperience`, `WidgetsPlatformRuntime`, `StartExperiencesApp`), `comms` (`MSTeams`, `MicrosoftTeams`, `SkypeApp`, `People`, `YourPhone`, `CrossDevice`), `media_bloat` (`Clipchamp`, `3DBuilder`, `Microsoft3DViewer`, `MixedReality.Portal`, `Print3D`, `ZuneVideo`, `ZuneMusic`), `bing_consumer` (`BingNews`, `BingWeather`, `BingSearch`, `BingFinance`, `BingSports`, `SolitaireCollection`, `Getstarted`, `FeedbackHub`, `Maps`, `MicrosoftFamily`, `QuickAssist`, `PCManager`, `DevHome`, `PowerAutomateDesktop`, `549981C3F5F10`), `oem_promos` (TikTok, Spotify, Netflix, Disney, Facebook, LinkedIn, PrimeVideo, OEM bloat).

### 2.4 OneDrive Purge & Shell Folder Recovery
- Terminate `OneDrive.exe`, uninstall via `winget` / `System32\OneDriveSetup.exe /uninstall` / `SysWOW64\OneDriveSetup.exe /uninstall`, unregister `OneDrive*` tasks, remove `Run` entries (including `C:\Users\Default\NTUSER.DAT`).
- **Data-Safe Shell Localization:** Check `Test-CloudOnlyFile` before moving; move local files from `OneDrive\{Desktop,Documents,Pictures}` to `%USERPROFILE%\{Desktop,Documents,Pictures}` (conflicts -> `%USERPROFILE%\OneDrive_Conflicts`); reset both `User Shell Folders` (`REG_EXPAND_SZ`) and `Shell Folders` (`REG_SZ`).
- Clean Explorer CLSID `{018D5C66-4533-4307-9B53-224DE2ED1FE6}` (`HKCU` NameSpace + `HKCR` + `WOW6432Node`) and enforce `HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive`: `DisableFileSync=1`, `DisableFileSyncNGSC=1`.

### 2.5 Ads, ContentDeliveryManager, SCOOBE, Spotlight & Start Bing
- `HKCU\...\ContentDeliveryManager`: zero all `ContentDeliveryAllowed`, `FeatureManagementEnabled`, `OemPreInstalledAppsEnabled`, `PreInstalledApps*`, `SilentInstalledAppsEnabled`, `SoftLandingEnabled`, `SubscribedContent*`, `SystemPaneSuggestionsEnabled`, `RotatingLockScreen*`.
- `UserProfileEngagement\ScoobeSystemSettingEnabled=0`, `Explorer\Advanced\{Start_IrisRecommendations,ShowSyncProviderNotifications,Start_AccountNotifications}=0`.
- `HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent`: `DisableWindowsConsumerFeatures=1`, `DisableConsumerAccountStateContent=1`, `DisableCloudOptimizedContent=1`, `DisableTailoredExperiencesWithDiagnosticData=1`, `DisableCopilotPinScreen=1`.
- `HKLM\SOFTWARE\Policies\Microsoft\Windows\Explorer`: `DisableSearchBoxSuggestions=1`, `HideRecommendedSection=1`, `HideRecommendedPersonalizedSites=1`; `Policies\Microsoft\PushToInstall\DisablePushToInstall=1`.
- Desktop Spotlight: `HKCU\SOFTWARE\Policies\Microsoft\Windows\CloudContent\DisableSpotlightCollectionOnDesktop=1`.

### 2.6 Telemetry, Defender Cloud/AI, Office Telemetry & Opt-In Hosts
- **Core Telemetry:** `AllowTelemetry=0`, `EnableActivityFeed=0`, `PublishUserActivities=0`, `UploadUserActivities=0`, `AdvertisingInfo\DisabledByGroupPolicy=1`, `WER\Disabled=1`, `POWERSHELL_TELEMETRY_OPTOUT=1`.
- **Services (with `KeepServiceStartup` guard):** `DiagTrack` (`Disabled` / Revert `Automatic`), `dmwappushservice` (`Disabled` / Revert `Manual`), `WerSvc` (`Disabled` / Revert `Manual`).
- **Scheduled Tasks (disable, never delete binaries):** AppCompat (`Microsoft Compatibility Appraiser*`, `ProgramDataUpdater`), `Autochk\Proxy`, CEIP (`Consolidator`, `KernelCeipTask`, `UsbCeip`, `BthSQM`, `Uploader`), `DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector`, `WER\QueueReporting`, `Feedback\Siuf\DmClient*`.
- **Office 15.0/16.0/M365 Telemetry:** `Policies\Microsoft\Office\16.0\osm\{preventedapplications,preventedsolutiontypes}`, `OSM\{EnableLogging,EnableUpload}=0`, `ClientTelemetry\DisableTelemetry=1`, `Common\QMEnable=0`, `Feedback\Enabled=0`, plus disable `\Microsoft\Office\OfficeTelemetryAgent*` tasks.
- **Defender Cloud/AI (RTP & Anti-Cheat Preserved):** `Set-MpPreference -MAPSReporting 0 -SubmitSamplesConsent 2 -DisableBlockAtFirstSeen $true -DisableCoreService1DSTelemetry $true -DisableCoreServiceECSIntegration $true` + matching `Policies\Microsoft\Windows Defender\{Spynet,Features,Reporting}` keys + `MRT\DontReportInfectionInformation=1`.
- **Opt-In Hosts (`hostsBlocking: false` default):** Tagged `# managed by FCKWIN` blocklist containing only the ~30 safe `[standard]` telemetry/WER domains from `Privacy.sexy-Revamped` (strictly excluding Store/WU/Auth/CDN domains).

### 2.7 `gpedit.msc` Policy Engine & Default User Persistence
- **Local GPO Sync (`lib/PolicyEngine.ps1`):** Adopt `Sophia-Script`'s zero-binary in-memory C# `Registry.pol` + `gpt.ini` writer (gated on `Test-Path "$env:SystemRoot\System32\gpedit.msc"`, gracefully skipped on Home editions) paired with live `HKLM`/`HKCU` registry writes so every policy is both immediately active and visible in `gpedit.msc`.
- **Default User Persistence:** Load `C:\Users\Default\NTUSER.DAT` under unique key `HKU\FCKWIN_Default_<Guid>`, apply HKCU-scoped Ads/SCOOBE/OneDrive-Run cleanups, force `[GC]::Collect()`, and always `reg unload` inside `finally`.

### 2.8 Watchdog & Windows Update Control
- **Windows Update (`modules/WindowsUpdate.ps1`):** `TargetReleaseVersion=1` (pin to current `DisplayVersion`), `DeferFeatureUpdates=1` + `DeferFeatureUpdatesPeriodInDays=365`, `AU\AUOptions=2` (notify before download/install), `AU\NoAutoRebootWithLoggedOnUsers=1`, `AU\AUPowerManagement=0`, `ExcludeWUDriversInQualityUpdate=1`, `DeliveryOptimization\DODownloadMode=0`, `UX\Settings\AllowMUUpdateService=0` (disables "Other Microsoft products").
- **Self-Healing Watchdog (`modules/Watchdog.ps1`):** Deploys runtime scripts to ACL-locked `C:\ProgramData\FCKWIN` (`SYSTEM` + `Administrators` FullControl; Users ReadOnly — eliminates SYSTEM privilege-escalation vector) and registers `\FCKWIN\SelfHeal` as `SYSTEM` (Highest) with **dual triggers**:
  1. Daily at `03:00` (`DailyTrigger`, `DisallowStartIfOnBatteries=false`, `StartWhenAvailable=true`).
  2. Event trigger on `System` log: `Microsoft-Windows-WindowsUpdateClient` Event ID `19` (install success) and `20` (install failure/retry).
  - Runs `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\ProgramData\FCKWIN\fckwin.ps1" -Apply -Silent`, using a named Mutex to prevent concurrent runs and writing a single-line summary to `logs\fckwin.log` only when drift is detected.
