# FCKWIN Module: Telemetry (DiagTrack/dmwappush/WerSvc, Tasks, Office Telemetry, Defender Cloud/AI, Opt-In Hosts)

Set-StrictMode -Version Latest

$script:HostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'

function Get-TelemetryTasks {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.telemetry
    $matched = @()
    foreach ($t in $Context.ServicesTasks.scheduledTasks) {
        if ($t.module -ne 'telemetry') { continue }
        if ($t.PSObject.Properties['subFlag'] -and $t.subFlag) {
            $flag = [string]$t.subFlag
            if (-not ($cfg.PSObject.Properties[$flag] -and $cfg.$flag)) { continue }
        }
        $found = Get-ScheduledTask -TaskPath $t.path -TaskName $t.pattern -ErrorAction SilentlyContinue
        if ($found) { $matched += $found }
    }
    return $matched
}

function Test-HostsDrift {
    param([Parameter(Mandatory)]$Context)
    if (-not $Context.Profile.modules.telemetry.hostsBlocking) { return $false }
    if (-not (Test-Path -LiteralPath $script:HostsPath)) { return $false }
    $hostsCfg = Read-JsonFile -Path (Join-Path $Context.RootDir 'config\hosts-telemetry.json')
    $raw = [System.IO.File]::ReadAllText($script:HostsPath, [System.Text.Encoding]::UTF8)
    foreach ($d in $hostsCfg.domains) {
        if ($raw -notmatch [regex]::Escape($d)) { return $true }
    }
    return $false
}

function Set-HostsTelemetry {
    param([Parameter(Mandatory)]$Context, [switch]$Remove, [switch]$DryRun)
    if (-not (Test-Path -LiteralPath $script:HostsPath)) { return $false }
    $hostsCfg = Read-JsonFile -Path (Join-Path $Context.RootDir 'config\hosts-telemetry.json')
    $marker = [string]$hostsCfg.marker
    $lines = [System.IO.File]::ReadAllLines($script:HostsPath)
    $cleaned = @($lines | Where-Object { $_ -notlike "*$marker*" })

    if ($Remove) {
        if ($cleaned.Count -eq $lines.Count) { return $false }
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "HOSTS: Remove $($lines.Count - $cleaned.Count) FCKWIN entries" -LogFile $Context.LogFile -Silent:$Context.Silent
            return $true
        }
        Write-Utf8NoBom -Path $script:HostsPath -Content (($cleaned -join "`r`n") + "`r`n")
        return $true
    }

    $added = @()
    foreach ($d in $hostsCfg.domains) {
        $added += "0.0.0.0 $d $marker"
    }
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "HOSTS: Write $($added.Count) safe telemetry entries" -LogFile $Context.LogFile -Silent:$Context.Silent
        return $true
    }
    $final = @($cleaned) + @($added)
    Write-Utf8NoBom -Path $script:HostsPath -Content (($final -join "`r`n") + "`r`n")
    return $true
}

function Test-Telemetry {
    param([Parameter(Mandatory)]$Context)
    $items = @()
    $items += Test-PolicyEntries -Context $Context -ModuleName 'telemetry'

    foreach ($s in ($Context.ServicesTasks.services | Where-Object { $_.module -eq 'telemetry' })) {
        $cur = Get-ServiceStartModeSafe -Name $s.name
        if ($cur -and $cur -ne $s.targetStartType) {
            $items += "Service $($s.name) is $cur (target: $($s.targetStartType))"
        }
    }
    foreach ($tk in (Get-TelemetryTasks -Context $Context)) {
        if ($tk.State -ne 'Disabled') {
            $items += "Telemetry Task enabled: $($tk.TaskPath)$($tk.TaskName)"
        }
    }
    if (Test-HostsDrift -Context $Context) {
        $items += 'Hosts telemetry blocklist incomplete'
    }
    return (New-FckAuditResult -Module 'Telemetry' -Items $items)
}

function Invoke-Telemetry {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.telemetry
    $applied = 0; $skipped = 0; $errors = @()

    $polRes = Invoke-PolicyEntries -Context $Context -ModuleName 'telemetry' -DryRun:$DryRun
    $applied += $polRes.Applied; $skipped += $polRes.Skipped

    # Services (DiagTrack, dmwappushservice, WerSvc)
    foreach ($s in ($Context.ServicesTasks.services | Where-Object { $_.module -eq 'telemetry' })) {
        if (Set-ServiceStartModeSafe -Name $s.name -StartType $s.targetStartType -StopIfDisabling -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
            $applied++
        } else { $skipped++ }
    }

    # Scheduled Tasks (disable only — never delete system binaries)
    foreach ($tk in (Get-TelemetryTasks -Context $Context)) {
        if ($tk.State -eq 'Disabled') { $skipped++; continue }
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "DISABLE TASK $($tk.TaskPath)$($tk.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            Disable-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction SilentlyContinue | Out-Null
            Write-FckLog -Level 'APPLY' -Message "DISABLE TASK $($tk.TaskPath)$($tk.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
        }
        $applied++
    }

    # PowerShell telemetry opt-out
    if ([Environment]::GetEnvironmentVariable('POWERSHELL_TELEMETRY_OPTOUT', 'Machine') -ne '1') {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message 'SET ENV Machine POWERSHELL_TELEMETRY_OPTOUT = 1' -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            [Environment]::SetEnvironmentVariable('POWERSHELL_TELEMETRY_OPTOUT', '1', 'Machine')
            Write-FckLog -Level 'APPLY' -Message 'SET ENV Machine POWERSHELL_TELEMETRY_OPTOUT = 1' -LogFile $Context.LogFile -Silent:$Context.Silent
        }
        $applied++
    }

    # Defender Cloud/Sample/ECS telemetry (Real-Time Protection & Anti-Cheat preserved)
    if ($cfg.disableDefenderCloudTelemetry) {
        $mp = try { Get-MpPreference -ErrorAction SilentlyContinue } catch { $null }
        if ($null -eq $mp -or $mp.MAPSReporting -ne 0 -or $mp.SubmitSamplesConsent -ne 2) {
            if ($DryRun) {
                Write-FckLog -Level 'DRYRUN' -Message 'SET Defender Cloud/Sample telemetry off (RTP preserved)' -LogFile $Context.LogFile -Silent:$Context.Silent
            } else {
                try {
                    Set-MpPreference -MAPSReporting 0 -SubmitSamplesConsent 2 -DisableBlockAtFirstSeen $true -ErrorAction SilentlyContinue
                    Set-MpPreference -DisableCoreService1DSTelemetry $true -DisableCoreServiceECSIntegration $true -ErrorAction SilentlyContinue
                    Write-FckLog -Level 'APPLY' -Message 'SET Defender Cloud/Sample telemetry off (RTP preserved)' -LogFile $Context.LogFile -Silent:$Context.Silent
                } catch {}
            }
            $applied++
        } else { $skipped++ }
    }

    # Opt-in Hosts telemetry blocking (disabled by default in profile.json)
    if ($cfg.hostsBlocking -and (Test-HostsDrift -Context $Context)) {
        if (Set-HostsTelemetry -Context $Context -DryRun:$DryRun) { $applied++ }
    }

    return (New-FckActionResult -Module 'Telemetry' -Applied $applied -Skipped $skipped -Errors $errors)
}

function Undo-Telemetry {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $reverted = Undo-PolicyEntries -Context $Context -ModuleName 'telemetry' -DryRun:$DryRun
    $baseline = Get-FckBaselineState -Context $Context

    foreach ($s in ($Context.ServicesTasks.services | Where-Object { $_.module -eq 'telemetry' })) {
        $orig = $s.originalStartType
        if ($baseline -and $baseline.services.PSObject.Properties[$s.name]) {
            $orig = [string]$baseline.services.($s.name)
        }
        if (Set-ServiceStartModeSafe -Name $s.name -StartType $orig -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
            $reverted++
        }
    }
    foreach ($tk in (Get-TelemetryTasks -Context $Context)) {
        if (-not $DryRun) { Enable-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction SilentlyContinue | Out-Null }
        $reverted++
    }
    if (-not $DryRun) {
        try {
            Set-MpPreference -MAPSReporting 2 -SubmitSamplesConsent 1 -DisableBlockAtFirstSeen $false -ErrorAction SilentlyContinue
        } catch {}
    }
    Set-HostsTelemetry -Context $Context -Remove -DryRun:$DryRun | Out-Null
    return (New-FckActionResult -Module 'Telemetry' -Applied $reverted)
}
