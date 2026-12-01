# FCKWIN — Personal, Persistent, Self-Healing Windows Debloat & Anti-Microsoft Engine
# Requires Windows PowerShell 5.1 (Admin)

[CmdletBinding()]
param(
    [switch]$Audit,
    [switch]$DryRun,
    [switch]$Apply,
    [switch]$Undo,
    [switch]$UnlockEdge,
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
    @{ Key = 'edge';          Name = 'Edge';          File = 'modules\Edge.ps1' },
    @{ Key = 'ai';            Name = 'AI';            File = 'modules\AI.ps1' },
    @{ Key = 'oneDrive';      Name = 'OneDrive';      File = 'modules\OneDrive.ps1' },
    @{ Key = 'appx';          Name = 'Appx';          File = 'modules\Appx.ps1' },
    @{ Key = 'adsAndUI';      Name = 'AdsAndUI';      File = 'modules\AdsAndUI.ps1' },
    @{ Key = 'telemetry';     Name = 'Telemetry';     File = 'modules\Telemetry.ps1' },
    @{ Key = 'windowsUpdate';     Name = 'WindowsUpdate';     File = 'modules\WindowsUpdate.ps1' },
    @{ Key = 'watchdog';          Name = 'Watchdog';          File = 'modules\Watchdog.ps1' },
    @{ Key = 'shellUX';           Name = 'ShellUX';           File = 'modules\ShellUX.ps1' },
    @{ Key = 'thirdPartyPrivacy'; Name = 'ThirdPartyPrivacy'; File = 'modules\ThirdPartyPrivacy.ps1' },
    @{ Key = 'performance';       Name = 'Performance';       File = 'modules\Performance.ps1' },
    @{ Key = 'maintenance';       Name = 'Maintenance';       File = 'modules\Maintenance.ps1' }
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

function Invoke-FckAudit {
    param($Context, [string[]]$Filter)
    $mods = Get-SelectedModules -Context $Context -Filter $Filter
    $totalDrift = 0
    Write-FckLog -Level 'INFO' -Message "=== FCKWIN AUDIT ($($Context.OsInfo.ProductName) $($Context.OsInfo.DisplayVersion) Build $($Context.OsInfo.BuildNumber)) ===" -LogFile $Context.LogFile -Silent:$Context.Silent
    $idx = 0
    foreach ($m in $mods) {
        $idx++
        Write-FckLog -Level 'INFO' -Message ("[{0}/{1}] Auditing {2}..." -f $idx, $mods.Count, $m.Name) -Silent:$Context.Silent
        $fn = "Test-$($m.Name)"
        $res = & $fn -Context $Context
        $totalDrift += $res.DriftCount
        $lvl = if ($res.DriftCount -gt 0) { 'DRIFT' } else { 'INFO' }
        Write-FckLog -Level $lvl -Message "[$($m.Name)] Drift items: $($res.DriftCount)" -LogFile $Context.LogFile -Silent:$Context.Silent
        foreach ($it in $res.Items) {
            Write-FckLog -Level 'DRIFT' -Message "  - $it" -LogFile $Context.LogFile -Silent:$Context.Silent
        }
    }
    Write-FckLog -Level 'INFO' -Message "Audit complete. Total drift items: $totalDrift | Log: $($Context.LogFile)" -LogFile $Context.LogFile -Silent:$Context.Silent
    return $totalDrift
}

function Sync-WatchdogProfile {
    param([Parameter(Mandatory)]$Context)
    $deployCfgDir = 'C:\ProgramData\FCKWIN\config'
    $deployProfile = Join-Path $deployCfgDir 'profile.json'
    if ($Context.RootDir.TrimEnd('\') -ieq 'C:\ProgramData\FCKWIN') { return }
    if (-not (Test-Path -LiteralPath $deployCfgDir)) { return }
    try {
        Copy-Item -LiteralPath $Context.ProfilePath -Destination $deployProfile -Force -ErrorAction Stop
        Write-FckLog -Level 'INFO' -Message "Synced profile.json -> $deployProfile" -LogFile $Context.LogFile -Silent:$Context.Silent
    } catch {
        Write-FckLog -Level 'WARN' -Message "Failed to sync Watchdog profile ($deployProfile): $($_.Exception.Message)" -LogFile $Context.LogFile -Silent:$Context.Silent
    }
}

function Invoke-FckApply {
    param($Context, [string[]]$Filter, [switch]$IsDryRun, [switch]$DriftOnly)
    $mods = Get-SelectedModules -Context $Context -Filter $Filter
    # Drift-only short-circuit in Watchdog / Run Now mode
    if (($Context.Silent -or $DriftOnly) -and -not $IsDryRun) {
        $driftFound = $false
        foreach ($m in $mods) {
            if ($m.Key -eq 'watchdog' -or $m.Key -eq 'maintenance') { continue }
            $r = & "Test-$($m.Name)" -Context $Context
            if ($r.DriftCount -gt 0) { $driftFound = $true; break }
        }
        if (-not $driftFound) {
            Write-FckLog -Level 'INFO' -Message 'No drift detected — all enabled modules are already clean.' -Silent:$Context.Silent
            return
        }
    }

    $modeTag = if ($IsDryRun) { 'DRYRUN' } else { 'APPLY' }
    Write-FckLog -Level 'INFO' -Message "=== FCKWIN $modeTag ($($Context.OsInfo.ProductName) $($Context.OsInfo.DisplayVersion) Build $($Context.OsInfo.BuildNumber)) ===" -LogFile $Context.LogFile -Silent:$Context.Silent
    Invoke-FckBaselineBackup -Context $Context -DryRun:$IsDryRun | Out-Null

    $totalApplied = 0; $totalSkipped = 0; $totalErrors = 0; $idx = 0
    foreach ($m in $mods) {
        $idx++
        if (($Context.Silent -or $DriftOnly) -and ($m.Key -eq 'watchdog' -or $m.Key -eq 'maintenance')) { continue }
        Write-FckLog -Level 'INFO' -Message ("[{0}/{1}] Running {2} ({3})..." -f $idx, $mods.Count, $m.Name, $modeTag) -Silent:$Context.Silent
        $fn = "Invoke-$($m.Name)"
        $res = & $fn -Context $Context -DryRun:$IsDryRun
        $totalApplied += $res.Applied
        $totalSkipped += $res.Skipped
        $totalErrors  += $res.Errors.Count
        Write-FckLog -Level $modeTag -Message "[$($m.Name)] Applied=$($res.Applied) Skipped=$($res.Skipped) Errors=$($res.Errors.Count)" -LogFile $Context.LogFile -Silent:$Context.Silent
        foreach ($err in $res.Errors) {
            Write-FckLog -Level 'WARN' -Message "  ! $err" -LogFile $Context.LogFile -Silent:$Context.Silent
        }
    }
    if (-not $IsDryRun -and -not $Context.Silent) {
        Sync-WatchdogProfile -Context $Context
    }
    Write-FckLog -Level 'INFO' -Message "=== Done ($modeTag) | Applied=$totalApplied | Skipped=$totalSkipped | Errors=$totalErrors | Log: $($Context.LogFile) ===" -LogFile $Context.LogFile -Silent:$Context.Silent
}

function Invoke-FckUndo {
    param($Context, [string[]]$Filter, [switch]$IsDryRun)
    $mods = Get-SelectedModules -Context $Context -Filter $Filter -IncludeDisabled
    $idx = 0
    foreach ($m in $mods) {
        $idx++
        Write-FckLog -Level 'INFO' -Message ("[{0}/{1}] Reverting {2}..." -f $idx, $mods.Count, $m.Name) -Silent:$Context.Silent
        $fn = "Undo-$($m.Name)"
        $res = & $fn -Context $Context -DryRun:$IsDryRun
        Write-FckLog -Level 'UNDO' -Message "[$($m.Name)] Reverted=$($res.Applied)" -LogFile $Context.LogFile -Silent:$Context.Silent
    }
}

function Show-FckMenu {
    param($Context)
    while ($true) {
        Clear-Host
        Write-Host '============================================================' -ForegroundColor Cyan
        Write-Host " FCKWIN Engine | $($Context.OsInfo.ProductName) $($Context.OsInfo.DisplayVersion) (Build $($Context.OsInfo.BuildNumber))" -ForegroundColor Cyan
        Write-Host " gpedit.msc: $($Context.OsInfo.HasGpedit) | Profile: $($Context.ProfilePath)" -ForegroundColor DarkGray
        Write-Host '============================================================' -ForegroundColor Cyan
        Write-Host " Modules (enter 1-$($ModuleRegistry.Count) to toggle ON/OFF):" -ForegroundColor White
        for ($i = 0; $i -lt $ModuleRegistry.Count; $i++) {
            $m = $ModuleRegistry[$i]
            $on = [bool]$Context.Profile.modules.($m.Key).enabled
            $tag = if ($on) { '[ON ]' } else { '[OFF]' }
            $col = if ($on) { 'Green' } else { 'DarkGray' }
            $extra = ''
            if ($m.Key -eq 'edge') {
                $wvMode = if ($Context.Profile.modules.edge.removeWebView2) { 'REMOVE WebView2' } else { 'KEEP WebView2' }
                $extra = " ($wvMode)"
            }
            Write-Host ("  [{0,2}] {1} {2}{3}" -f ($i + 1), $tag, $m.Name, $extra) -ForegroundColor $col
        }
        Write-Host ''
        if ($Context.Profile.modules.appx.enabled -and $Context.Profile.modules.appx.categories.xbox) {
            Write-Host ' [NOTE] appx.categories.xbox=true (removes Xbox apps & disables Xbl* services).' -ForegroundColor DarkYellow
            Write-Host '        Set "xbox": false in config\profile.json if you use Xbox Game Pass or Store game sign-in.' -ForegroundColor DarkYellow
            Write-Host ''
        }
        Write-Host ' Actions:' -ForegroundColor White
        Write-Host '  [A] Audit (read-only drift check)' -ForegroundColor Yellow
        Write-Host '  [D] DryRun (simulate Apply, zero changes)' -ForegroundColor Cyan
        Write-Host '  [P] Apply (backup + enforce enabled modules)' -ForegroundColor Green
        Write-Host '  [N] Run Now (silent drift cleanup)   | [M] Run Maintenance (DISM/Temp)' -ForegroundColor Green
        Write-Host '  [U] Undo (revert all modules)' -ForegroundColor Magenta
        Write-Host '  [E] Unlock Edge (WU 0x800F0922)      | [V] Toggle Keep/Remove WebView2' -ForegroundColor DarkYellow
        Write-Host '  [W] Install Watchdog                 | [R] Remove Watchdog' -ForegroundColor White
        Write-Host '  [Q] Quit' -ForegroundColor Gray
        Write-Host ''
        $choice = (Read-Host 'Select option').Trim()

        $num = 0
        if ([int]::TryParse($choice, [ref]$num) -and $num -ge 1 -and $num -le $ModuleRegistry.Count) {
            $k = $ModuleRegistry[$num - 1].Key
            $Context.Profile.modules.$k.enabled = -not [bool]$Context.Profile.modules.$k.enabled
            Write-Utf8NoBom -Path $Context.ProfilePath -Content ($Context.Profile | ConvertTo-Json -Depth 8)
            Sync-WatchdogProfile -Context $Context
            continue
        }
        switch ($choice.ToUpperInvariant()) {
            'A' { Invoke-FckAudit -Context $Context; Read-Host 'Press Enter to continue' | Out-Null }
            'D' { Invoke-FckApply -Context $Context -IsDryRun; Read-Host 'Press Enter to continue' | Out-Null }
            'P' {
                Invoke-FckApply -Context $Context
                $rst = (Read-Host 'Restart Explorer now to apply UI/Shell changes? [y/N]').Trim()
                if ($rst -ieq 'y') { Stop-Process -Name 'explorer' -Force -ErrorAction SilentlyContinue }
                Read-Host 'Press Enter to continue' | Out-Null
            }
            'N' { Invoke-FckApply -Context $Context -DriftOnly; Read-Host 'Press Enter to continue' | Out-Null }
            'M' { Invoke-Maintenance -Context $Context | Out-Null; Read-Host 'Press Enter to continue' | Out-Null }
            'U' {
                Invoke-FckUndo -Context $Context
                $rst = (Read-Host 'Restart Explorer now? [y/N]').Trim()
                if ($rst -ieq 'y') { Stop-Process -Name 'explorer' -Force -ErrorAction SilentlyContinue }
                Read-Host 'Press Enter to continue' | Out-Null
            }
            'E' { Unlock-EdgeForUpdate -Context $Context; Read-Host 'Press Enter to continue' | Out-Null }
            'V' {
                $Context.Profile.modules.edge.removeWebView2 = -not [bool]$Context.Profile.modules.edge.removeWebView2
                Write-Utf8NoBom -Path $Context.ProfilePath -Content ($Context.Profile | ConvertTo-Json -Depth 8)
                Sync-WatchdogProfile -Context $Context
            }
            'W' { Invoke-Watchdog -Context $Context | Out-Null; Read-Host 'Press Enter to continue' | Out-Null }
            'R' { Undo-Watchdog -Context $Context | Out-Null; Read-Host 'Press Enter to continue' | Out-Null }
            'Q' { return }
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
    $isMutating = $Apply -or $Undo -or $UnlockEdge -or $InstallWatchdog -or $RemoveWatchdog
    if ($isMutating -and -not $DryRun) {
        $mutex = Enter-FckMutex
    }

    if ($UnlockEdge) {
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
