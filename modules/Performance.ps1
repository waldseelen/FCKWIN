# FCKWIN Module: Performance (Anti-Cheat Safe Power, Game Mode/HAGS, MMCSS, Foreground CPU, NTFS, IPv4 Hygiene)

Set-StrictMode -Version Latest

function Get-PerformanceRegEntries {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.performance
    $list = @()

    if ($cfg.disableFastStartup) {
        $list += @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'; Name = 'HiberbootEnabled'; Type = 'DWord'; Value = 0; Undo = 1 }
    }
    if ($cfg.gameModeAndHags) {
        $list += @{ Path = 'HKCU:\Software\Microsoft\GameBar'; Name = 'AllowAutoGameMode';   Type = 'DWord'; Value = 1; Undo = 1 }
        $list += @{ Path = 'HKCU:\Software\Microsoft\GameBar'; Name = 'AutoGameModeEnabled'; Type = 'DWord'; Value = 1; Undo = 0 }
        $list += @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'; Name = 'HwSchMode'; Type = 'DWord'; Value = 2; Undo = 1 }
    }
    if ($cfg.mmcssAndForegroundCpu) {
        $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
        $list += @{ Path = $mm; Name = 'SystemResponsiveness'; Type = 'DWord'; Value = 10; Undo = 20 }
        $list += @{ Path = "$mm\Tasks\Games"; Name = 'GPU Priority';        Type = 'DWord';  Value = 8;      Undo = 8 }
        $list += @{ Path = "$mm\Tasks\Games"; Name = 'Priority';            Type = 'DWord';  Value = 6;      Undo = 2 }
        $list += @{ Path = "$mm\Tasks\Games"; Name = 'Scheduling Category'; Type = 'String'; Value = 'High'; Undo = 'Medium' }
        $list += @{ Path = "$mm\Tasks\Games"; Name = 'SFIO Priority';       Type = 'String'; Value = 'High'; Undo = 'Normal' }
        $list += @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl'; Name = 'Win32PrioritySeparation'; Type = 'DWord'; Value = 38; Undo = 2 }
    }
    if ($cfg.networkLatencyHygiene) {
        # Prefer IPv4 (0x20) without breaking IPv6; never disable NetworkThrottlingIndex or enable bbr2
        $list += @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters'; Name = 'DisabledComponents'; Type = 'DWord'; Value = 32; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters'; Name = 'DisableBandwidthThrottling'; Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
    }
    return $list
}

function Test-Performance {
    param([Parameter(Mandatory)]$Context)
    $items = @()
    foreach ($e in (Get-PerformanceRegEntries -Context $Context)) {
        $cur = Get-RegistryValueSafe -Path $e.Path -Name $e.Name
        if (-not $cur.Exists -or ([string]$cur.Value -ne [string]$e.Value)) {
            $items += "Performance $($e.Path)\$($e.Name) != $($e.Value)"
        }
    }
    return (New-FckAuditResult -Module 'Performance' -Items $items)
}

function Invoke-Performance {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.performance
    $applied = 0; $skipped = 0

    foreach ($e in (Get-PerformanceRegEntries -Context $Context)) {
        $cur = Get-RegistryValueSafe -Path $e.Path -Name $e.Name
        if ($cur.Exists -and ([string]$cur.Value -eq [string]$e.Value)) { $skipped++; continue }
        Set-RegistryValueSafe -Path $e.Path -Name $e.Name -Type $e.Type -Value $e.Value -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }

    if ($cfg.disableHibernation) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message 'POWER: powercfg /hibernate off' -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            Invoke-NativeSafe -FilePath 'powercfg.exe' -ArgumentList @('/hibernate', 'off') | Out-Null
            Set-RegistryValueSafe -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\FlyoutMenuSettings' -Name 'ShowHibernateOption' -Type 'DWord' -Value 0 -LogFile $Context.LogFile -Silent:$Context.Silent
            Write-FckLog -Level 'APPLY' -Message 'POWER: powercfg /hibernate off' -LogFile $Context.LogFile -Silent:$Context.Silent
        }
        $applied++
    }

    if ($cfg.ultimatePerformancePlan) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message 'POWER: Activate Ultimate Performance power plan' -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            $listRes = Invoke-NativeSafe -FilePath 'powercfg.exe' -ArgumentList @('/list')
            $existing = $listRes.Lines | Select-String 'Ultimate Performance' | Select-Object -First 1
            if (-not $existing) {
                $dupRes = Invoke-NativeSafe -FilePath 'powercfg.exe' -ArgumentList @('/duplicatescheme', 'e9a42b02-d5df-448d-aa00-03f14749eb61')
                if ($dupRes.Output -match '([0-9a-fA-F-]{36})') {
                    Invoke-NativeSafe -FilePath 'powercfg.exe' -ArgumentList @('/setactive', $Matches[1]) | Out-Null
                }
            } elseif ($existing.Line -match '([0-9a-fA-F-]{36})') {
                Invoke-NativeSafe -FilePath 'powercfg.exe' -ArgumentList @('/setactive', $Matches[1]) | Out-Null
            }
            Write-FckLog -Level 'APPLY' -Message 'POWER: Ultimate Performance power plan activated' -LogFile $Context.LogFile -Silent:$Context.Silent
        }
        $applied++
    }

    if ($cfg.ntfsWriteReduction) {
        $fsKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'
        $la = Get-RegistryValueSafe -Path $fsKey -Name 'NtfsDisableLastAccessUpdate'
        $s8 = Get-RegistryValueSafe -Path $fsKey -Name 'NtfsDisable8dot3NameCreation'
        $laOk = $la.Exists -and (([uint32]$la.Value -band [uint32]1) -eq 1)
        $s8Ok = $s8.Exists -and ([uint32]$s8.Value -eq 1)
        if ($laOk -and $s8Ok) {
            $skipped++
        } else {
            if ($DryRun) {
                Write-FckLog -Level 'DRYRUN' -Message 'NTFS: fsutil disablelastaccess=1 & 8dot3name=1' -LogFile $Context.LogFile -Silent:$Context.Silent
            } else {
                Invoke-NativeSafe -FilePath 'fsutil.exe' -ArgumentList @('behavior', 'set', 'disablelastaccess', '1') | Out-Null
                Invoke-NativeSafe -FilePath 'fsutil.exe' -ArgumentList @('8dot3name', 'set', '1') | Out-Null
                Write-FckLog -Level 'APPLY' -Message 'NTFS: fsutil disablelastaccess=1 & 8dot3name=1' -LogFile $Context.LogFile -Silent:$Context.Silent
            }
            $applied++
        }
    }

    return (New-FckActionResult -Module 'Performance' -Applied $applied -Skipped $skipped)
}

function Undo-Performance {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $reverted = 0
    foreach ($e in (Get-PerformanceRegEntries -Context $Context)) {
        if ($e.Undo -eq '<RemoveEntry>') {
            if (Remove-RegistryValueSafe -Path $e.Path -Name $e.Name -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) { $reverted++ }
        } else {
            Set-RegistryValueSafe -Path $e.Path -Name $e.Name -Type $e.Type -Value $e.Undo -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
            $reverted++
        }
    }
    if (-not $DryRun) {
        if ($Context.Profile.modules.performance.disableHibernation) {
            Invoke-NativeSafe -FilePath 'powercfg.exe' -ArgumentList @('/hibernate', 'on') | Out-Null
        }
        if ($Context.Profile.modules.performance.ultimatePerformancePlan) {
            Invoke-NativeSafe -FilePath 'powercfg.exe' -ArgumentList @('/setactive', '381b4222-f694-41f0-9685-ff5bb260df2e') | Out-Null
        }
        if ($Context.Profile.modules.performance.ntfsWriteReduction) {
            Invoke-NativeSafe -FilePath 'fsutil.exe' -ArgumentList @('behavior', 'set', 'disablelastaccess', '2') | Out-Null
            Invoke-NativeSafe -FilePath 'fsutil.exe' -ArgumentList @('8dot3name', 'set', '2') | Out-Null
        }
    }
    return (New-FckActionResult -Module 'Performance' -Applied $reverted)
}
