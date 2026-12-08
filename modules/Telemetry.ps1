# FCKWIN Module: Telemetry (DiagTrack/dmwappush/WerSvc, Tasks, Office Telemetry, Defender Cloud/AI, Opt-In Hosts)

Set-StrictMode -Version Latest

$script:HostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$script:TelemetryFirewallExes = @(
    (Join-Path $env:SystemRoot 'System32\CompatTelRunner.exe'),
    (Join-Path $env:SystemRoot 'System32\DeviceCensus.exe'),
    (Join-Path $env:SystemRoot 'System32\wermgr.exe'),
    (Join-Path $env:SystemRoot 'System32\WerFault.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeUpdate\MicrosoftEdgeUpdate.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeUpdate\CopilotUpdate.exe')
)

function Get-TelemetryServices {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.telemetry
    $list = @()
    foreach ($s in @($Context.ServicesTasks.services | Where-Object { $_.module -eq 'telemetry' })) {
        if ($s.PSObject.Properties['subFlag'] -and $s.subFlag) {
            $flag = [string]$s.subFlag
            if (-not ($cfg.PSObject.Properties[$flag] -and $cfg.$flag)) { continue }
        }
        $list += $s
    }
    return $list
}

function Get-TelemetryTasks {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.telemetry
    $allTasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue)
    $matched = @()
    foreach ($t in $Context.ServicesTasks.scheduledTasks) {
        if ($t.module -ne 'telemetry') { continue }
        if ($t.PSObject.Properties['subFlag'] -and $t.subFlag) {
            $flag = [string]$t.subFlag
            if (-not ($cfg.PSObject.Properties[$flag] -and $cfg.$flag)) { continue }
        }
        $found = @($allTasks | Where-Object { $_.TaskPath -ieq $t.path -and $_.TaskName -like $t.pattern })
        if ($found.Count -gt 0) { $matched += $found }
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

    foreach ($s in @(Get-TelemetryServices -Context $Context)) {
        $cur = Get-ServiceStartModeSafe -Name $s.name
        if ($cur -and $cur -ne $s.targetStartType) {
            $items += "Service $($s.name) is $cur (target: $($s.targetStartType))"
        }
    }
    if ($Context.ServicesTasks.PSObject.Properties['userTemplateServices']) {
        foreach ($us in @($Context.ServicesTasks.userTemplateServices | Where-Object { $_.module -eq 'telemetry' })) {
            $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$($us.name)"
            if (Test-Path -LiteralPath $regPath) {
                $cur = Get-RegistryValueSafe -Path $regPath -Name 'Start'
                if (-not $cur.Exists -or ([int]$cur.Value -ne 4)) {
                    $items += "User template service $($us.name) Start=$($cur.Value) (target: 4/Disabled)"
                }
            }
        }
    }
    foreach ($tk in @(Get-TelemetryTasks -Context $Context)) {
        if ($tk.State -ne 'Disabled') {
            $items += "Telemetry Task enabled: $($tk.TaskPath)$($tk.TaskName)"
        }
    }
    if (Test-HostsDrift -Context $Context) {
        $items += 'Hosts telemetry blocklist incomplete'
    }
    $fwExisting = @{}
    foreach ($r in @(Get-NetFirewallRule -DisplayName 'FCKWIN_Block_*' -ErrorAction SilentlyContinue)) {
        $fwExisting[$r.DisplayName] = [string]$r.Enabled
    }
    foreach ($exe in $script:TelemetryFirewallExes) {
        $rn = "FCKWIN_Block_$(Split-Path -Leaf $exe)"
        if (-not $fwExisting.ContainsKey($rn) -or $fwExisting[$rn] -ne 'True') {
            $items += "Outbound Firewall rule missing: $rn"
        }
    }
    return (New-FckAuditResult -Module 'Telemetry' -Items $items)
}

function Invoke-Telemetry {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.telemetry
    $applied = 0; $skipped = 0; $errors = @()

    $polRes = Invoke-PolicyEntries -Context $Context -ModuleName 'telemetry' -DryRun:$DryRun
    $applied += $polRes.Applied; $skipped += $polRes.Skipped

    # Services (Windows telemetry, diagnostics, legacy & OEM bloat; optional aggressiveServices gated)
    foreach ($s in @(Get-TelemetryServices -Context $Context)) {
        if (Set-ServiceStartModeSafe -Name $s.name -StartType $s.targetStartType -StopIfDisabling -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
            $applied++
        } else { $skipped++ }
    }

    # Per-user template services (stop live *_LUID instances + lock HKLM template Start=4)
    if ($Context.ServicesTasks.PSObject.Properties['userTemplateServices']) {
        foreach ($us in @($Context.ServicesTasks.userTemplateServices | Where-Object { $_.module -eq 'telemetry' })) {
            $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$($us.name)"
            if (-not (Test-Path -LiteralPath $regPath)) { continue }
            $cur = Get-RegistryValueSafe -Path $regPath -Name 'Start'
            if ($cur.Exists -and ([int]$cur.Value -eq 4)) { $skipped++; continue }
            if ($DryRun) {
                Write-FckLog -Level 'DRYRUN' -Message "DISABLE USER SERVICE TEMPLATE $($us.name) (Start=4) + stop $($us.name)_*" -LogFile $Context.LogFile -Silent:$Context.Silent
            } else {
                Get-Service -Name "$($us.name)_*" -ErrorAction SilentlyContinue | Stop-Service -Force -ErrorAction SilentlyContinue
                Set-RegistryValueSafe -Path $regPath -Name 'Start' -Type 'DWord' -Value 4 -IgnoreAccessDenied -LogFile $Context.LogFile -Silent:$Context.Silent
            }
            $applied++
        }
    }

    # Scheduled Tasks (stop & disable with state verification — never fake APPLY on protected tasks)
    foreach ($tk in @(Get-TelemetryTasks -Context $Context)) {
        if ($tk.State -eq 'Disabled') { $skipped++; continue }
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "DISABLE TASK $($tk.TaskPath)$($tk.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
            $applied++
        } else {
            try {
                Stop-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction SilentlyContinue
                Disable-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction Stop | Out-Null
                $v = Get-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction SilentlyContinue
                if ($v -and $v.State -eq 'Disabled') {
                    Write-FckLog -Level 'APPLY' -Message "DISABLE TASK $($tk.TaskPath)$($tk.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
                    $applied++
                } else {
                    Write-FckLog -Level 'WARN' -Message "TASK REMAINED ENABLED $($tk.TaskPath)$($tk.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
                }
            } catch {
                Write-FckLog -Level 'WARN' -Message "DISABLE TASK FAILED $($tk.TaskPath)$($tk.TaskName): $($_.Exception.Message)" -LogFile $Context.LogFile -Silent:$Context.Silent
            }
        }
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

    # Outbound Windows Firewall (WFP) rules for telemetry & EdgeUpdate binaries (safe for Store & WU)
    $fwMap = @{}
    foreach ($r in @(Get-NetFirewallRule -DisplayName 'FCKWIN_Block_*' -ErrorAction SilentlyContinue)) { $fwMap[$r.DisplayName] = $r }
    foreach ($exe in $script:TelemetryFirewallExes) {
        $rn = "FCKWIN_Block_$(Split-Path -Leaf $exe)"
        if ($fwMap.ContainsKey($rn) -and [string]$fwMap[$rn].Enabled -eq 'True') { $skipped++; continue }
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "FIREWALL BLOCK Outbound $rn ($exe)" -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            try {
                if ($fwMap.ContainsKey($rn)) {
                    Enable-NetFirewallRule -DisplayName $rn -ErrorAction Stop | Out-Null
                } else {
                    New-NetFirewallRule -DisplayName $rn -Direction Outbound -Action Block -Program $exe -Profile Any -Enabled True -ErrorAction Stop | Out-Null
                }
                Write-FckLog -Level 'APPLY' -Message "FIREWALL BLOCK Outbound $rn ($exe)" -LogFile $Context.LogFile -Silent:$Context.Silent
            } catch {
                $errors += "Firewall rule failed ($rn): $($_.Exception.Message)"
            }
        }
        $applied++
    }

    return (New-FckActionResult -Module 'Telemetry' -Applied $applied -Skipped $skipped -Errors $errors)
}

function Undo-Telemetry {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $reverted = Undo-PolicyEntries -Context $Context -ModuleName 'telemetry' -DryRun:$DryRun
    $baseline = Get-FckBaselineState -Context $Context

    foreach ($s in @($Context.ServicesTasks.services | Where-Object { $_.module -eq 'telemetry' })) {
        $orig = $s.originalStartType
        if ($baseline -and $baseline.services.PSObject.Properties[$s.name]) {
            $orig = [string]$baseline.services.($s.name)
        }
        if (Set-ServiceStartModeSafe -Name $s.name -StartType $orig -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
            $reverted++
        }
    }
    if ($Context.ServicesTasks.PSObject.Properties['userTemplateServices']) {
        foreach ($us in @($Context.ServicesTasks.userTemplateServices | Where-Object { $_.module -eq 'telemetry' })) {
            $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$($us.name)"
            if (Test-Path -LiteralPath $regPath) {
                Set-RegistryValueSafe -Path $regPath -Name 'Start' -Type 'DWord' -Value ([int]$us.originalStart) -DryRun:$DryRun -IgnoreAccessDenied -LogFile $Context.LogFile -Silent:$Context.Silent
                $reverted++
            }
        }
    }
    foreach ($tk in @(Get-TelemetryTasks -Context $Context)) {
        if (-not $DryRun) { Enable-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction SilentlyContinue | Out-Null }
        $reverted++
    }
    if (-not $DryRun) {
        try {
            Set-MpPreference -MAPSReporting 2 -SubmitSamplesConsent 1 -DisableBlockAtFirstSeen $false -ErrorAction SilentlyContinue
        } catch {}
    }
    Set-HostsTelemetry -Context $Context -Remove -DryRun:$DryRun | Out-Null
    if (-not $DryRun) {
        Remove-NetFirewallRule -DisplayName 'FCKWIN_Block_*' -ErrorAction SilentlyContinue
    }
    return (New-FckActionResult -Module 'Telemetry' -Applied $reverted)
}
