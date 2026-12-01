# FCKWIN

**I bought the hardware. I paid for the license. Stop installing TikTok, Copilot, and Microsoft Edge on my computer while I sleep.**

FCKWIN is a transparent, modular, idempotent, **self-healing** Windows 10/11 (24H2–26H2) debloat and anti-Microsoft engine written in pure **Windows PowerShell 5.1 + declarative JSON**. No compiled mystery `.exe` files, no `irm | iex` blind faith, and no crying when Patch Tuesday quietly reinstalls everything you deleted last month.

---

## Why This Exists (The Short Rant)

You run a debloater. You feel peace. Then Microsoft drops a Cumulative Update at 3:14 AM and suddenly:
- **Microsoft Edge** has risen from the grave like an uninvited Victorian ghost.
- **OneDrive** has kidnapped your `Desktop` and `Documents` folders again.
- **Copilot / Recall / Click to Do** are back in your taskbar, Settings, Notepad, and Paint.
- **SCOOBE** greets you with a full-screen *"Let's finish setting up your PC (please link your soul to Microsoft 365)"*.

Other tools run once and wish you good luck. **FCKWIN deploys a `SYSTEM` Watchdog** that wakes up every night at `03:00` and right after every `WindowsUpdateClient` event (`Event ID 19 / 20`) to quietly check if Microsoft touched anything—and if it did, puts it back in the ground.

---

## What It Protects (Zero-Breakage Guardrails)

Being angry at Microsoft is fun; bricking your own PC is not. FCKWIN enforces hard boundaries:
- **Kernel Anti-Cheat Safe:** Riot Vanguard, Easy Anti-Cheat (EAC), and BattlEye stay 100% happy. Never touches CFG, `VulnerableDriverBlocklistEnable`, TPM/Secure Boot/HVCI, or anti-cheat services.
- **Microsoft Store Works:** Store stays functional for manual installs; only background auto-downloads/promos are blocked (`AutoDownload = 2`).
- **WebView2 Preserved by Default:** PowerToys, installers, and modern apps keep working. Only the Edge browser is evicted (toggleable in `config/profile.json`).
- **Windows Update Doesn't Implode:** Security/quality updates stay alive, Feature Updates are pinned/deferred 365 days, drivers/Other MS Products/auto-reboots are disabled, and `--unlock-edge` is one command away if a major Feature Update ever stalls (`0x800F0922`).

---

## 12 Modular Weapons (`modules/`)

Every module is toggleable in [`config/profile.json`](config/profile.json), implements `Test` / `Invoke` / `Undo`, and is capped under 400 lines so you can audit every single line yourself:

1. **`Edge`** — WebView2-safe Win32 + AppX uninstall (`EndOfLife` keys cleaned), 24H2 `IntegratedServicesRegionPolicySet.json` patch, `EdgeUpdate` policies + non-domain `CdpNames` bypass, fixed `Microsoft\Edge` ACL folder lock, `OpenWebSearch` `microsoft-edge:` redirector, and `--unlock-edge` escape hatch.
2. **`AI`** — Kills Copilot, Recall (optional feature + tasks), Click to Do, Paint/Notepad AI, Gaming Copilot WinRT, Ask Copilot shell extension, and sets `WSAIFabricSvc` to `Manual` (no sketchy forged `.cab` hacks).
3. **`OneDrive`** — Kills & uninstalls OneDrive, safely moves local files back to `%USERPROFILE%\{Desktop,Documents,Pictures}` (skipping cloud-only stubs), cleans Explorer CLSIDs, and locks `DisableFileSync`.
4. **`Appx`** — Deprovision-first removal across 8 categories (`xbox`, `office`, `ai`, `widgets`, `comms`, `mediaBloat`, `bingConsumer`, `oemPromos`) with a hard `protected` allowlist for Store, Terminal, Codecs, Calculator, and Defender UI.
   > **Xbox Game Pass / Store Game Sign-In Notice:** `appx.categories.xbox` is `true` by default (which removes Xbox apps and disables `XblAuthManager`, `XblGameSave`, `XboxNetApiSvc`, and `XboxGipSvc`). If you use Xbox Game Pass or Microsoft Store games requiring Xbox sign-in, set `"xbox": false` in [`config/profile.json`](config/profile.json) before running `--apply`.
5. **`AdsAndUI`** — Zeroes `ContentDeliveryManager`, SCOOBE, Spotlight, Start Bing search, and sync/backup toast nags—including `C:\Users\Default\NTUSER.DAT` for future user profiles.
6. **`Telemetry`** — Disables `DiagTrack`, `dmwappushservice`, `WerSvc`, telemetry/CEIP scheduled tasks, Office 15/16 telemetry, Defender Cloud/Sample/1DS telemetry (keeping Real-Time Protection ON), plus optional opt-in `hosts` blocking (`false` by default).
7. **`WindowsUpdate`** — Pins current `DisplayVersion`, defers Feature Updates 365 days, `AUOptions = 2`, disables auto-reboot, WU driver updates, P2P Delivery Optimization (`DODownloadMode = 0`), and Other MS Products.
8. **`Watchdog`** — Copies runtime to ACL-locked `C:\ProgramData\FCKWIN` and registers `\FCKWIN\SelfHeal` as `SYSTEM` (Daily `03:00` + `WindowsUpdateClient` Event ID `19/20`, with `HKU\S-1-5-21-*` user hive mirroring).
9. **`ShellUX`** — Classic Win10 right-click menu, Taskbar `End Task`, show file extensions/hidden files, hide Explorer Home & Gallery, hide Settings Home upsell page, disable FolderType auto-discovery, disable Sticky Keys & mouse acceleration, `LongPathsEnabled`.
10. **`ThirdPartyPrivacy`** — Prevents Win11 24H2 automatic BitLocker device encryption (`PreventDeviceEncryption = 1`), disables Clipboard Cloud Sync (keeps local `Win+V`), and applies telemetry/AI policies for Chrome, Firefox, Brave, NVIDIA (without breaking NVIDIA App), VS Code, Visual Studio, `.NET/Next/Nuxt/Astro` CLIs, and Adobe.
11. **`Performance`** — Disables Fast Startup, enables Game Mode + HAGS, tunes MMCSS (`SystemResponsiveness = 10`, Games priority), `Win32PrioritySeparation = 0x26`, NTFS `disablelastaccess` + `8dot3name`, and IPv4 preference (`0x20`) without breaking IPv6.
12. **`Maintenance`** — On-demand `DISM /StartComponentCleanup /NoRestart`, `%TEMP%`/WER/Minidump cleanup, and optional WU download cache reset.

---

## Usage (Windows 10/11 Admin)

Double-click **`fckwin.bat`** for the interactive CLI menu (toggle modules `1–12`, Audit, DryRun, Apply, Undo, Unlock Edge, Watchdog), or run headless flags:

```bat
:: Read-only audit (changes nothing, reports what Microsoft snuck back in)
fckwin.bat --audit

:: Full simulation (shows every exact registry/service/task/ACL action)
fckwin.bat --dryrun

:: Backup baseline + enforce enabled modules
fckwin.bat --apply

:: Silent on-demand drift cleanup (same mode the Watchdog runs)
fckwin.bat --now

:: Emergency Feature Update recovery (unlocks Edge ACLs & update blocks)
fckwin.bat --unlock-edge

:: Revert everything (or a single module)
fckwin.bat --undo
fckwin.bat --undo --module Edge
```

---

## Engineering Docs

- [`AUDIT_MATRIX.md`](AUDIT_MATRIX.md) — 22-repository technical synthesis and technique selection.
- [`CONFLICT_AND_RISK_REPORT.md`](CONFLICT_AND_RISK_REPORT.md) — Hard blacklist and Anti-Cheat / Store / WU safety boundaries.
- [`ARCHITECTURE_BLUEPRINT.md`](ARCHITECTURE_BLUEPRINT.md) — Execution pipeline, module contracts, and JSON schemas.

---

## Disclaimer

This tool modifies Windows Registry, Group Policy (`Registry.pol`), AppX packages, services, scheduled tasks, and NTFS ACLs. Always run `--audit` and `--dryrun` first, keep the auto-generated `backups/` folder, and test before deploying anywhere you care about.
