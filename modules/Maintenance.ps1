# FCKWIN Module: Maintenance (Safe on-demand DISM WinSxS cleanup, Temp/WER/Minidump purge, optional WU cache reset)

Set-StrictMode -Version Latest

function Get-DirectorySizeMB {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    try {
        $sum = (Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if (-not $sum) { return 0 }
        return [math]::Round(($sum / 1MB), 1)
    } catch { return 0 }
}

function Test-Maintenance {
    param([Parameter(Mandatory)]$Context)
    $items = @()
    $tempMB = Get-DirectorySizeMB -Path $env:TEMP
    if ($tempMB -ge 250) { $items += "User TEMP folder size: ${tempMB} MB" }
    $werPath = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\WER\Temp'
    $werMB = Get-DirectorySizeMB -Path $werPath
    if ($werMB -ge 50) { $items += "WER Temp size: ${werMB} MB" }
    $wuDl = Join-Path $env:SystemRoot 'SoftwareDistribution\Download'
    $wuMB = Get-DirectorySizeMB -Path $wuDl
    if ($Context.Profile.modules.maintenance.resetWindowsUpdateCache -and $wuMB -ge 500) {
        $items += "SoftwareDistribution\Download cache: ${wuMB} MB"
    }
    return (New-FckAuditResult -Module 'Maintenance' -Items $items)
}

function Invoke-Maintenance {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.maintenance
    $applied = 0; $skipped = 0; $errors = @()

    if ($cfg.cleanTempAndCrashDumps) {
        $targets = @(
            $env:TEMP,
            (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\WER\Temp'),
            (Join-Path $env:SystemRoot 'Minidump')
        )
        foreach ($dir in $targets) {
            if (-not (Test-Path -LiteralPath $dir)) { continue }
            $mb = Get-DirectorySizeMB -Path $dir
            if ($DryRun) {
                Write-FckLog -Level 'DRYRUN' -Message "CLEAN $dir (~${mb} MB, skipping locked files)" -LogFile $Context.LogFile -Silent:$Context.Silent
            } else {
                Write-FckLog -Level 'APPLY' -Message "CLEAN $dir (~${mb} MB, skipping locked files)" -LogFile $Context.LogFile -Silent:$Context.Silent
                Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            }
            $applied++
        }
    }

    # Safe WinSxS component cleanup (omits /ResetBase so installed updates remain uninstallable)
    if ($cfg.dismComponentCleanup) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message 'RUN dism.exe /Online /Cleanup-Image /StartComponentCleanup /NoRestart' -LogFile $Context.LogFile -Silent:$Context.Silent
            $applied++
        } else {
            Write-FckLog -Level 'INFO' -Message 'Running DISM /StartComponentCleanup (may take 1-3 minutes)...' -LogFile $Context.LogFile -Silent:$Context.Silent
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $dismArgs = @('/Online', '/Cleanup-Image', '/StartComponentCleanup', '/NoRestart')
            $dismExit = 0; $dismSummary = ''
            if ($Context.Silent) {
                $dismRes = Invoke-NativeSafe -FilePath 'dism.exe' -ArgumentList $dismArgs
                $dismExit = $dismRes.ExitCode
                $dismSummary = ($dismRes.Lines | Select-Object -Last 3) -join ' | '
            } else {
                & dism.exe @dismArgs
                $dismExit = $LASTEXITCODE
            }
            $sw.Stop()
            $sec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
            if ($dismExit -eq 0) {
                Write-FckLog -Level 'APPLY' -Message "DISM /StartComponentCleanup succeeded (exit=0, ${sec}s)" -LogFile $Context.LogFile -Silent:$Context.Silent
                $applied++
            } else {
                $errors += "DISM /StartComponentCleanup failed (exit=$dismExit, ${sec}s): $dismSummary"
            }
        }
    }

    # Optional Windows Update download cache reset (stops wuauserv/bits cleanly and restarts them)
    if ($cfg.resetWindowsUpdateCache) {
        $wuDl = Join-Path $env:SystemRoot 'SoftwareDistribution\Download'
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "RESET WU Cache: stop wuauserv/bits -> clear $wuDl -> restart" -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            try {
                Stop-Service -Name 'wuauserv', 'BITS' -Force -ErrorAction SilentlyContinue
                if (Test-Path -LiteralPath $wuDl) {
                    Get-ChildItem -LiteralPath $wuDl -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                }
            } finally {
                Start-Service -Name 'BITS', 'wuauserv' -ErrorAction SilentlyContinue
            }
        }
        $applied++
    }

    return (New-FckActionResult -Module 'Maintenance' -Applied $applied -Skipped $skipped -Errors $errors)
}

function Undo-Maintenance {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    Write-FckLog -Level 'INFO' -Message 'Maintenance cleanup is stateless (temp/cache purge); nothing to revert.' -LogFile $Context.LogFile -Silent:$Context.Silent
    return (New-FckActionResult -Module 'Maintenance' -Applied 0 -Skipped 1)
}
