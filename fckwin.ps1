# FCKWIN — Personal, Persistent, Self-Healing Windows Debloat & Anti-Microsoft Engine
# Requires Windows PowerShell 5.1 (Admin)

[CmdletBinding()]
param(
    [switch]$Audit,
    [switch]$DryRun,
    [switch]$Apply,
    [switch]$Undo,
    [switch]$UnlockEdge,
    [switch]$InstallWebView2,
    [switch]$RemoveWebView2,
    [switch]$InstallWatchdog,
    [switch]$RemoveWatchdog,
    [switch]$Silent,
    [string[]]$Module
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$RootDir = Split-Path -Parent $MyInvocation.MyCommand.Path

# Load core libraries
. (Join-Path $RootDir 'lib\Common.ps1')
. (Join-Path $RootDir 'lib\PolicyEngine.ps1')
. (Join-Path $RootDir 'lib\Backup.ps1')
. (Join-Path $RootDir 'lib\EdgeHelpers.ps1')

# Load modules
$ModuleRegistry = @(
    @{ Key = 'edge';              Name = 'Edge';              File = 'modules\Edge.ps1';              Desc = 'Kill Edge, EdgeUpdate, CopilotUpdate & WebView2' },
    @{ Key = 'ai';                Name = 'AI';                File = 'modules\AI.ps1';                Desc = 'Disable Copilot, Recall, Click to Do, Paint/Notepad AI' },
    @{ Key = 'oneDrive';          Name = 'OneDrive';          File = 'modules\OneDrive.ps1';          Desc = 'Purge OneDrive & restore local Desktop/Docs/Pictures' },
    @{ Key = 'appx';              Name = 'Appx';              File = 'modules\Appx.ps1';              Desc = 'Remove bloat AppX (Store/Terminal/Calc kept safe)' },
    @{ Key = 'adsAndUI';          Name = 'AdsAndUI';          File = 'modules\AdsAndUI.ps1';          Desc = 'Kill SCOOBE, Spotlight, Bing Start & nag toasts' },
    @{ Key = 'telemetry';         Name = 'Telemetry';         File = 'modules\Telemetry.ps1';         Desc = 'Disable DiagTrack, CEIP tasks, Office/Defender telemetry' },
    @{ Key = 'windowsUpdate';     Name = 'WindowsUpdate';     File = 'modules\WindowsUpdate.ps1';     Desc = 'Pin release, defer 365d, no drivers/auto-reboot' },
    @{ Key = 'watchdog';          Name = 'Watchdog';          File = 'modules\Watchdog.ps1';          Desc = 'SYSTEM Self-Heal (03:00 + Logon + WU Event 19/20)' },
    @{ Key = 'shellUX';           Name = 'ShellUX';           File = 'modules\ShellUX.ps1';           Desc = 'Win10 context menu, End Task, show ext, clean Explorer' },
    @{ Key = 'thirdPartyPrivacy'; Name = 'ThirdPartyPrivacy'; File = 'modules\ThirdPartyPrivacy.ps1'; Desc = 'No auto-BitLocker, browser/NVIDIA/VSCode/Adobe privacy' },
    @{ Key = 'performance';       Name = 'Performance';       File = 'modules\Performance.ps1';       Desc = 'No Fast Startup, Game Mode/HAGS, MMCSS, NTFS tuning' },
    @{ Key = 'maintenance';       Name = 'Maintenance';       File = 'modules\Maintenance.ps1';       Desc = 'On-demand DISM cleanup & Temp/WER/Minidump purge' }
)
foreach ($m in $ModuleRegistry) {
    . (Join-Path $RootDir $m.File)
}

function New-FckContext {
    $os = Get-FckOsInfo
    return [PSCustomObject]@{
        RootDir       = $RootDir
        ProfilePath   = Join-Path $RootDir 'config\profile.json'
        Profile       = Read-JsonFile -Path (Join-Path $RootDir 'config\profile.json')
        Policies      = Read-JsonFile -Path (Join-Path $RootDir 'config\policies.json')
        AppsBlacklist = Read-JsonFile -Path (Join-Path $RootDir 'config\apps-blacklist.json')
        ServicesTasks = Read-JsonFile -Path (Join-Path $RootDir 'config\services-tasks.json')
        OsInfo        = $os
        BackupDir     = Join-Path $RootDir 'backups'
        LogFile       = Join-Path $RootDir 'logs\fckwin.log'
        Silent        = [bool]$Silent
    }
}

function Get-SelectedModules {
    param($Context, [string[]]$Filter, [switch]$IncludeDisabled)
    $out = @()
    foreach ($m in $ModuleRegistry) {
        if ($Filter -and $Filter.Count -gt 0) {
            if ($Filter -notcontains $m.Name -and $Filter -notcontains $m.Key) { continue }
        }
        if (-not $IncludeDisabled) {
            $cfg = $Context.Profile.modules.($m.Key)
            if (-not $cfg -or -not $cfg.enabled) { continue }
        }
        $out += $m
    }
    return $out
}

function Get-FckLiveStatus {
    $edgePresent = (Test-Path -LiteralPath (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'))
    $updPresent  = (Test-Path -LiteralPath (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeUpdate\MicrosoftEdgeUpdate.exe')) -or
                   (Test-Path -LiteralPath (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeUpdate\CopilotUpdate.exe'))
    $wv2Present  = (Test-Path -LiteralPath (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeWebView\Application'))
    $wdTask = Get-ScheduledTask -TaskPath '\FCKWIN\' -TaskName 'SelfHeal' -ErrorAction SilentlyContinue
    $wdState = if ($wdTask -and $wdTask.State -ne 'Disabled') { 'ACTIVE' } elseif ($wdTask) { 'DISABLED' } else { 'NOT INSTALLED' }
    return [PSCustomObject]@{
        Edge       = if ($edgePresent) { 'PRESENT' }   else { 'PURGED' }
        EdgeUpdate = if ($updPresent)  { 'ACTIVE' }    else { 'KILLED' }
        WebView2   = if ($wv2Present)  { 'INSTALLED' } else { 'PURGED' }
        Watchdog   = $wdState
    }
}

function Invoke-FckAudit {
    param($Context, [string[]]$Filter)
    $mods = @(Get-SelectedModules -Context $Context -Filter $Filter)
    $totalDrift = 0
    Write-FckLog -Level 'INFO' -Message "=== FCKWIN AUDIT ($($Context.OsInfo.ProductName) $($Context.OsInfo.DisplayVersion) Build $($Context.OsInfo.BuildNumber)) ===" -LogFile $Context.LogFile -Silent:$Context.Silent
    if ($mods.Count -eq 0) {
        Write-FckLog -Level 'WARN' -Message 'No modules enabled/selected for Audit.' -LogFile $Context.LogFile -Silent:$Context.Silent
        return 0
    }
    $idx = 0
    foreach ($m in $mods) {
        $idx++
        Write-FckLog -Level 'INFO' -Message ("[{0}/{1}] Auditing {2}..." -f $idx, $mods.Count, $m.Name) -Silent:$Context.Silent
        try {
            $res = & "Test-$($m.Name)" -Context $Context
            $totalDrift += $res.DriftCount
            $lvl = if ($res.DriftCount -gt 0) { 'DRIFT' } else { 'INFO' }
            Write-FckLog -Level $lvl -Message "[$($m.Name)] Drift items: $($res.DriftCount)" -LogFile $Context.LogFile -Silent:$Context.Silent
            foreach ($it in @($res.Items)) {
                Write-FckLog -Level 'DRIFT' -Message "  - $it" -LogFile $Context.LogFile -Silent:$Context.Silent
            }
        } catch {
            Write-FckLog -Level 'ERROR' -Message "[$($m.Name)] Audit failed: $($_.Exception.Message) ($($_.InvocationInfo.ScriptName):$($_.InvocationInfo.ScriptLineNumber))" -LogFile $Context.LogFile -Silent:$Context.Silent
        }
    }
    Write-FckLog -Level 'INFO' -Message "Audit complete. Total drift items: $totalDrift | Log: $($Context.LogFile)" -LogFile $Context.LogFile -Silent:$Context.Silent
    return $totalDrift
}

function Sync-WatchdogProfile {
    param([Parameter(Mandatory)]$Context)
    $deployRoot = 'C:\ProgramData\FCKWIN'
    if ($Context.RootDir.TrimEnd('\') -ieq $deployRoot) { return }
    if (-not (Test-Path -LiteralPath $deployRoot)) { return }
    try {
        Copy-Item -LiteralPath (Join-Path $Context.RootDir 'fckwin.ps1') -Destination (Join-Path $deployRoot 'fckwin.ps1') -Force -ErrorAction Stop
        foreach ($sub in @('config', 'lib', 'modules')) {
            $dst = Join-Path $deployRoot $sub
            if (-not (Test-Path -LiteralPath $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
            Copy-Item -Path (Join-Path $Context.RootDir "$sub\*") -Destination $dst -Recurse -Force -ErrorAction Stop
        }
        Write-FckLog -Level 'INFO' -Message "Synced runtime & config -> $deployRoot" -LogFile $Context.LogFile -Silent:$Context.Silent
    } catch {
        Write-FckLog -Level 'WARN' -Message "Failed to sync Watchdog runtime ($deployRoot): $($_.Exception.Message)" -LogFile $Context.LogFile -Silent:$Context.Silent
    }
}

function Invoke-FckApply {
    param($Context, [string[]]$Filter, [switch]$IsDryRun, [switch]$DriftOnly)
    $mods = @(Get-SelectedModules -Context $Context -Filter $Filter)
    if ($mods.Count -eq 0) {
        Write-FckLog -Level 'WARN' -Message 'No modules enabled/selected — nothing to apply.' -LogFile $Context.LogFile -Silent:$Context.Silent
        return
    }
    # Drift-only short-circuit in Watchdog / Run Now mode: collect ONLY drifted modules
    if (($Context.Silent -or $DriftOnly) -and -not $IsDryRun) {
        $driftedMods = @()
        foreach ($m in $mods) {
            if ($m.Key -eq 'watchdog' -or $m.Key -eq 'maintenance') { continue }
            try {
                $r = & "Test-$($m.Name)" -Context $Context
                if ($r.DriftCount -gt 0) { $driftedMods += $m }
            } catch {
                Write-FckLog -Level 'WARN' -Message "Watchdog drift check error in [$($m.Name)]: $($_.Exception.Message)" -LogFile $Context.LogFile -Silent:$Context.Silent
                $driftedMods += $m
            }
        }
        if ($driftedMods.Count -eq 0) {
            Write-FckLog -Level 'INFO' -Message 'Watchdog/RunNow heartbeat: 0 drift detected — all enabled modules are clean.' -LogFile $Context.LogFile -Silent:$Context.Silent
            return
        }
        $mods = $driftedMods
    }

    $modeTag = if ($IsDryRun) { 'DRYRUN' } else { 'APPLY' }
    Write-FckLog -Level 'INFO' -Message "=== FCKWIN $modeTag ($($Context.OsInfo.ProductName) $($Context.OsInfo.DisplayVersion) Build $($Context.OsInfo.BuildNumber)) ===" -LogFile $Context.LogFile -Silent:$Context.Silent
    Invoke-FckBaselineBackup -Context $Context -DryRun:$IsDryRun | Out-Null

    $totalApplied = 0; $totalSkipped = 0; $totalErrors = 0; $idx = 0
    foreach ($m in $mods) {
        $idx++
        if (($Context.Silent -or $DriftOnly) -and ($m.Key -eq 'watchdog' -or $m.Key -eq 'maintenance')) { continue }
        Write-FckLog -Level 'INFO' -Message ("[{0}/{1}] Running {2} ({3})..." -f $idx, $mods.Count, $m.Name, $modeTag) -Silent:$Context.Silent
        try {
            $res = & "Invoke-$($m.Name)" -Context $Context -DryRun:$IsDryRun
            $errs = @($res.Errors)
            $totalApplied += $res.Applied
            $totalSkipped += $res.Skipped
            $totalErrors  += $errs.Count
            Write-FckLog -Level $modeTag -Message "[$($m.Name)] Applied=$($res.Applied) Skipped=$($res.Skipped) Errors=$($errs.Count)" -LogFile $Context.LogFile -Silent:$Context.Silent
            foreach ($err in $errs) {
                Write-FckLog -Level 'WARN' -Message "  ! $err" -LogFile $Context.LogFile -Silent:$Context.Silent
            }
        } catch {
            $totalErrors++
            Write-FckLog -Level 'ERROR' -Message "[$($m.Name)] Failed: $($_.Exception.Message) ($($_.InvocationInfo.ScriptName):$($_.InvocationInfo.ScriptLineNumber))" -LogFile $Context.LogFile -Silent:$Context.Silent
        }
    }
    if (-not $IsDryRun -and -not $Context.Silent) {
        Sync-WatchdogProfile -Context $Context
        $st = Get-FckLiveStatus
        Write-FckLog -Level 'INFO' -Message "Live Verify -> Edge=$($st.Edge) | EdgeUpdate=$($st.EdgeUpdate) | Watchdog=$($st.Watchdog)" -LogFile $Context.LogFile -Silent:$Context.Silent
    }
    Write-FckLog -Level 'INFO' -Message "=== Done ($modeTag) | Applied=$totalApplied | Skipped=$totalSkipped | Errors=$totalErrors | Log: $($Context.LogFile) ===" -LogFile $Context.LogFile -Silent:$Context.Silent
}

function Invoke-FckUndo {
    param($Context, [string[]]$Filter, [switch]$IsDryRun)
    $mods = @(Get-SelectedModules -Context $Context -Filter $Filter -IncludeDisabled)
    $idx = 0
    foreach ($m in $mods) {
        $idx++
        Write-FckLog -Level 'INFO' -Message ("[{0}/{1}] Reverting {2}..." -f $idx, $mods.Count, $m.Name) -Silent:$Context.Silent
        try {
            $res = & "Undo-$($m.Name)" -Context $Context -DryRun:$IsDryRun
            Write-FckLog -Level 'UNDO' -Message "[$($m.Name)] Reverted=$($res.Applied)" -LogFile $Context.LogFile -Silent:$Context.Silent
        } catch {
            Write-FckLog -Level 'ERROR' -Message "[$($m.Name)] Undo failed: $($_.Exception.Message)" -LogFile $Context.LogFile -Silent:$Context.Silent
        }
    }
}

function Save-FckProfile {
    param($Context)
    Write-Utf8NoBom -Path $Context.ProfilePath -Content ($Context.Profile | ConvertTo-Json -Depth 8)
    Sync-WatchdogProfile -Context $Context
}

function Show-FckMenu {
    param($Context)
    while ($true) {
        Clear-Host
        $st = Get-FckLiveStatus
        $wvMode = if ($Context.Profile.modules.edge.removeWebView2) { 'REMOVE' } else { 'KEEP' }
        Write-Host '==============================================================================' -ForegroundColor Cyan
        Write-Host " FCKWIN Engine | $($Context.OsInfo.ProductName) $($Context.OsInfo.DisplayVersion) (Build $($Context.OsInfo.BuildNumber)) | gpedit: $($Context.OsInfo.HasGpedit)" -ForegroundColor Cyan
        Write-Host -NoNewline ' Live Status   | Edge: ' -ForegroundColor DarkGray
        Write-Host -NoNewline $st.Edge -ForegroundColor $(if ($st.Edge -eq 'PURGED') { 'Green' } else { 'Red' })
        Write-Host -NoNewline ' | EdgeUpdate: ' -ForegroundColor DarkGray
        Write-Host -NoNewline $st.EdgeUpdate -ForegroundColor $(if ($st.EdgeUpdate -eq 'KILLED') { 'Green' } else { 'Red' })
        Write-Host -NoNewline ' | WebView2: ' -ForegroundColor DarkGray
        Write-Host -NoNewline "$($st.WebView2) ($wvMode)" -ForegroundColor $(if ($st.WebView2 -eq 'INSTALLED') { 'Cyan' } else { 'Yellow' })
        Write-Host -NoNewline ' | Watchdog: ' -ForegroundColor DarkGray
        Write-Host $st.Watchdog -ForegroundColor $(if ($st.Watchdog -eq 'ACTIVE') { 'Green' } else { 'Red' })
        Write-Host '==============================================================================' -ForegroundColor Cyan
        Write-Host " Modules (1-$($ModuleRegistry.Count) toggle | [+] All ON | [-] All OFF | tip: 'P 1' or 'A 1' for single module):" -ForegroundColor White
        for ($i = 0; $i -lt $ModuleRegistry.Count; $i++) {
            $m = $ModuleRegistry[$i]
            $on = [bool]$Context.Profile.modules.($m.Key).enabled
            $tag = if ($on) { '[ON ]' } else { '[OFF]' }
            $col = if ($on) { 'Green' } else { 'DarkGray' }
            Write-Host ("  [{0,2}] {1} {2,-18} - {3}" -f ($i + 1), $tag, $m.Name, $m.Desc) -ForegroundColor $col
        }
        Write-Host ''
        if ($Context.Profile.modules.appx.enabled -and $Context.Profile.modules.appx.categories.xbox) {
            Write-Host ' [NOTE] appx.categories.xbox=true (removes Xbox apps & disables Xbl* services).' -ForegroundColor DarkYellow
        }
        Write-Host ' Actions:' -ForegroundColor White
        Write-Host '  [A] Audit (read-only)         | [D] DryRun (simulate)          | [P] Apply (backup + enforce)' -ForegroundColor Yellow
        Write-Host '  [N] Run Now (drift cleanup)   | [M] Maintenance (DISM/Temp)    | [U] Undo (revert)' -ForegroundColor Green
        $vLabel = if ($st.WebView2 -eq 'INSTALLED') { '[V] Remove WebView2' } else { '[V] Install WebView2 (No Edge)' }
        Write-Host ("  [E] Unlock Edge (WU recovery) | {0,-30} | [W] Install / [R] Remove Watchdog" -f $vLabel) -ForegroundColor Cyan
        Write-Host '  [+] Enable All Modules        | [-] Disable All Modules        | [Q] Quit' -ForegroundColor Gray
        Write-Host ''
        $rawChoice = (Read-Host 'Select option').Trim()
        if (-not $rawChoice) { continue }

        # Parse optional single-module target (e.g. "A 1", "P 1", "D 1", "U 1")
        $parts = @($rawChoice -split '\s+')
        $cmd   = $parts[0].ToUpperInvariant()
        $modFilter = $null
        if ($parts.Count -ge 2) {
            $tNum = 0
            if ([int]::TryParse($parts[1], [ref]$tNum) -and $tNum -ge 1 -and $tNum -le $ModuleRegistry.Count) {
                $modFilter = @($ModuleRegistry[$tNum - 1].Name)
            } else {
                $modFilter = @($parts[1])
            }
        }

        $num = 0
        if ([int]::TryParse($rawChoice, [ref]$num) -and $num -ge 1 -and $num -le $ModuleRegistry.Count) {
            $k = $ModuleRegistry[$num - 1].Key
            $Context.Profile.modules.$k.enabled = -not [bool]$Context.Profile.modules.$k.enabled
            Save-FckProfile -Context $Context
            continue
        }
        try {
            switch ($cmd) {
                '+' {
                    foreach ($m in $ModuleRegistry) { $Context.Profile.modules.($m.Key).enabled = $true }
                    Save-FckProfile -Context $Context
                }
                '-' {
                    foreach ($m in $ModuleRegistry) { $Context.Profile.modules.($m.Key).enabled = $false }
                    Save-FckProfile -Context $Context
                }
                'A' { Invoke-FckAudit -Context $Context -Filter $modFilter | Out-Null; Read-Host 'Press Enter to continue' | Out-Null }
                'D' { Invoke-FckApply -Context $Context -Filter $modFilter -IsDryRun; Read-Host 'Press Enter to continue' | Out-Null }
                'P' {
                    Invoke-FckApply -Context $Context -Filter $modFilter
                    $rst = (Read-Host 'Restart Explorer now to apply UI/Shell changes? [y/N]').Trim()
                    if ($rst -ieq 'y') { Stop-Process -Name 'explorer' -Force -ErrorAction SilentlyContinue }
                    Read-Host 'Press Enter to continue' | Out-Null
                }
                'N' { Invoke-FckApply -Context $Context -Filter $modFilter -DriftOnly; Read-Host 'Press Enter to continue' | Out-Null }
                'M' { Invoke-Maintenance -Context $Context | Out-Null; Read-Host 'Press Enter to continue' | Out-Null }
                'U' {
                    Invoke-FckUndo -Context $Context -Filter $modFilter
                    $rst = (Read-Host 'Restart Explorer now? [y/N]').Trim()
                    if ($rst -ieq 'y') { Stop-Process -Name 'explorer' -Force -ErrorAction SilentlyContinue }
                    Read-Host 'Press Enter to continue' | Out-Null
                }
                'E' { Unlock-EdgeForUpdate -Context $Context; Read-Host 'Press Enter to continue' | Out-Null }
                'V' {
                    if ($st.WebView2 -eq 'INSTALLED') {
                        Remove-WebView2Only -Context $Context | Out-Null
                    } else {
                        Install-WebView2Only -Context $Context | Out-Null
                    }
                    Read-Host 'Press Enter to continue' | Out-Null
                }
                'W' { Invoke-Watchdog -Context $Context | Out-Null; Read-Host 'Press Enter to continue' | Out-Null }
                'R' { Undo-Watchdog -Context $Context | Out-Null; Read-Host 'Press Enter to continue' | Out-Null }
                'Q' { return }
                default {
                    Write-Host "Unknown option: '$rawChoice'" -ForegroundColor DarkYellow
                    Start-Sleep -Milliseconds 700
                }
            }
        } catch {
            Write-FckLog -Level 'ERROR' -Message "Action '$rawChoice' failed: $($_.Exception.Message) ($($_.InvocationInfo.ScriptName):$($_.InvocationInfo.ScriptLineNumber))" -LogFile $Context.LogFile
            Read-Host 'Press Enter to return to menu' | Out-Null
        }
    }
}

# --- Main Entrypoint ---
if (-not (Test-IsAdmin)) {
    Write-Host '[ERROR] FCKWIN requires Administrator privileges. Launch via fckwin.bat.' -ForegroundColor Red
    exit 1
}

$ctx = New-FckContext
$mutex = $null
try {
    $isMutating = $Apply -or $Undo -or $UnlockEdge -or $InstallWebView2 -or $RemoveWebView2 -or $InstallWatchdog -or $RemoveWatchdog
    if ($isMutating -and -not $DryRun) {
        $mutex = Enter-FckMutex
    }

    if ($InstallWebView2) {
        Install-WebView2Only -Context $ctx -DryRun:$DryRun | Out-Null
    } elseif ($RemoveWebView2) {
        Remove-WebView2Only -Context $ctx -DryRun:$DryRun | Out-Null
    } elseif ($UnlockEdge) {
        Unlock-EdgeForUpdate -Context $ctx -DryRun:$DryRun
    } elseif ($InstallWatchdog) {
        Invoke-Watchdog -Context $ctx -DryRun:$DryRun | Out-Null
    } elseif ($RemoveWatchdog) {
        Undo-Watchdog -Context $ctx -DryRun:$DryRun | Out-Null
    } elseif ($Audit) {
        Invoke-FckAudit -Context $ctx -Filter $Module | Out-Null
    } elseif ($Undo) {
        Invoke-FckUndo -Context $ctx -Filter $Module -IsDryRun:$DryRun
    } elseif ($Apply -or $DryRun) {
        Invoke-FckApply -Context $ctx -Filter $Module -IsDryRun:$DryRun
    } else {
        Show-FckMenu -Context $ctx
    }
} finally {
    Exit-FckMutex -Mutex $mutex
}
