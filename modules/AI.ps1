# FCKWIN Module: Windows AI (Copilot, Recall, Click to Do, Paint/Notepad AI, Gaming Copilot, WSAIFabricSvc)

Set-StrictMode -Version Latest

$script:AiIsrpsPath       = Join-Path $env:SystemRoot 'System32\IntegratedServicesRegionPolicySet.json'
$script:GamingCopilotKey  = 'HKLM:\SOFTWARE\Microsoft\WindowsRuntime\ActivatableClassId\Microsoft.Xbox.GamingAI.Companion.Host.GamingCompanionHostOptions'
$script:AskCopilotBlocked = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked'
$script:AskCopilotClsid   = '{CB3B0003-8088-4EDE-8769-8B354AB2FF8C}'

function Test-RecallEnabled {
    try {
        $feat = Get-WindowsOptionalFeature -Online -FeatureName 'Recall' -ErrorAction SilentlyContinue
        return ($null -ne $feat -and $feat.State -eq 'Enabled')
    } catch { return $false }
}

function Get-AiTasks {
    param([Parameter(Mandatory)]$Context)
    $matched = @()
    foreach ($t in ($Context.ServicesTasks.scheduledTasks | Where-Object { $_.module -eq 'ai' })) {
        $found = Get-ScheduledTask -TaskPath $t.path -TaskName $t.pattern -ErrorAction SilentlyContinue
        if ($found) { $matched += $found }
    }
    return $matched
}

function Test-RegistryKeyWritable {
    param([Parameter(Mandatory)][string]$PsPath)
    if (-not (Test-Path -LiteralPath $PsPath)) { return $true }
    try {
        $sub = $PsPath -replace '^HKLM:\\', ''
        $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($sub, $true)
        if ($k) { $k.Close(); return $true }
    } catch {}
    return $false
}

function Test-AI {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.ai
    $items = @()
    $items += Test-PolicyEntries -Context $Context -ModuleName 'ai'

    if ($cfg.disableRecallFeature -and (Test-RecallEnabled)) {
        $items += 'Windows Optional Feature [Recall] is Enabled'
    }
    $wsai = Get-ServiceStartModeSafe -Name 'WSAIFabricSvc'
    if ($wsai -and $wsai -ne 'Disabled') {
        $items += "Service WSAIFabricSvc is $wsai (target: Disabled)"
    }
    if ($cfg.disableGamingCopilot) {
        $gc = Get-RegistryValueSafe -Path $script:GamingCopilotKey -Name 'ActivationType'
        if ((-not $gc.Exists -or ([uint32]$gc.Value -ne [uint32]4294967295)) -and (Test-RegistryKeyWritable -PsPath $script:GamingCopilotKey)) {
            $items += 'Gaming Copilot ActivatableClassId not blocked'
        }
    }
    $blk = Get-RegistryValueSafe -Path $script:AskCopilotBlocked -Name $script:AskCopilotClsid
    if (-not $blk.Exists) {
        $items += 'Ask Copilot context menu shell extension not blocked'
    }
    foreach ($t in @(Get-AiTasks -Context $Context | Where-Object { $_.State -ne 'Disabled' })) {
        $items += "AI Scheduled Task enabled: $($t.TaskPath)$($t.TaskName)"
    }
    return (New-FckAuditResult -Module 'AI' -Items $items)
}

function Invoke-AI {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.ai
    $applied = 0; $skipped = 0; $errors = @()

    $polRes = Invoke-PolicyEntries -Context $Context -ModuleName 'ai' -DryRun:$DryRun
    $applied += $polRes.Applied; $skipped += $polRes.Skipped

    # Block Ask Copilot context menu & taskbar pins (idempotent)
    $blk = Get-RegistryValueSafe -Path $script:AskCopilotBlocked -Name $script:AskCopilotClsid
    if (-not $blk.Exists) {
        Set-RegistryValueSafe -Path $script:AskCopilotBlocked -Name $script:AskCopilotClsid -Type 'String' -Value 'Ask Copilot' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    } else { $skipped++ }
    foreach ($pin in @(
        @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'ShowCopilotButton'; Value = 0 },
        @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Taskband\AuxilliaryPins'; Name = 'CopilotPWAPin'; Value = 0 },
        @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Taskband\AuxilliaryPins'; Name = 'RecallPin'; Value = 0 }
    )) {
        $cur = Get-RegistryValueSafe -Path $pin.Path -Name $pin.Name
        if ($cur.Exists -and ([int]$cur.Value -eq $pin.Value)) { $skipped++; continue }
        Set-RegistryValueSafe -Path $pin.Path -Name $pin.Name -Type 'DWord' -Value $pin.Value -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }

    # Disable Recall optional feature (clean, reversible, no forged .cab)
    if ($cfg.disableRecallFeature -and (Test-RecallEnabled)) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message 'DISABLE Optional Feature: Recall (-Remove)' -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            Write-FckLog -Level 'APPLY' -Message 'DISABLE Optional Feature: Recall (-Remove)' -LogFile $Context.LogFile -Silent:$Context.Silent
            try {
                Disable-WindowsOptionalFeature -Online -FeatureName 'Recall' -Remove -NoRestart -ErrorAction Stop | Out-Null
            } catch {
                Invoke-NativeSafe -FilePath 'dism.exe' -ArgumentList @('/Online', '/Disable-Feature', '/FeatureName:Recall', '/Remove', '/NoRestart', '/Quiet') | Out-Null
            }
        }
        $applied++
    }

    # Disable WSAIFabricSvc (never promote Disabled -> Manual)
    if (Set-ServiceStartModeSafe -Name 'WSAIFabricSvc' -StartType 'Disabled' -StopIfDisabling -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
        $applied++
    }

    # Disable Recall & WindowsAI scheduled tasks (verify actual state, warn on failure)
    foreach ($t in @(Get-AiTasks -Context $Context | Where-Object { $_.State -ne 'Disabled' })) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "DISABLE TASK $($t.TaskPath)$($t.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
            $applied++
        } else {
            try {
                Stop-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction SilentlyContinue
                Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction Stop | Out-Null
                $verify = Get-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction SilentlyContinue
                if ($verify -and $verify.State -eq 'Disabled') {
                    Write-FckLog -Level 'APPLY' -Message "DISABLE TASK $($t.TaskPath)$($t.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
                    $applied++
                } else {
                    Write-FckLog -Level 'WARN' -Message "TASK REMAINED ENABLED $($t.TaskPath)$($t.TaskName) (protected by SYSTEM/TI)" -LogFile $Context.LogFile -Silent:$Context.Silent
                }
            } catch {
                Write-FckLog -Level 'WARN' -Message "DISABLE TASK FAILED $($t.TaskPath)$($t.TaskName): $($_.Exception.Message)" -LogFile $Context.LogFile -Silent:$Context.Silent
            }
        }
    }

    # Block Gaming Copilot WinRT activation (skip cleanly if TrustedInstaller-protected)
    if ($cfg.disableGamingCopilot) {
        $gc = Get-RegistryValueSafe -Path $script:GamingCopilotKey -Name 'ActivationType'
        if (-not $gc.Exists -or ([uint32]$gc.Value -ne [uint32]4294967295)) {
            if (-not (Test-RegistryKeyWritable -PsPath $script:GamingCopilotKey)) {
                Write-FckLog -Level 'INFO' -Message "Gaming Copilot key is TrustedInstaller-protected (skipped): $script:GamingCopilotKey" -LogFile $Context.LogFile -Silent:$Context.Silent
                $skipped++
            } elseif ($DryRun) {
                Write-FckLog -Level 'DRYRUN' -Message "BLOCK Gaming Copilot WinRT: $script:GamingCopilotKey" -LogFile $Context.LogFile -Silent:$Context.Silent
                $applied++
            } else {
                Set-RegistryValueSafe -Path $script:GamingCopilotKey -Name 'ActivationType' -Type 'DWord' -Value -1 -IgnoreAccessDenied -LogFile $Context.LogFile -Silent:$Context.Silent
                Set-RegistryValueSafe -Path $script:GamingCopilotKey -Name 'Server' -Type 'String' -Value '' -IgnoreAccessDenied -LogFile $Context.LogFile -Silent:$Context.Silent
                $applied++
            }
        } else { $skipped++ }
    }

    # Patch IntegratedServicesRegionPolicySet.json for Copilot & Recall (shared helper clears region.enabled)
    try {
        if (Set-IsrpsPolicyEntries -CommentPatterns @('*CoPilot*', '*Manage Recall*') -State 'disabled' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
            $applied++
        }
    } catch {
        $errors += "ISRPS AI patch warning: $($_.Exception.Message)"
    }

    return (New-FckActionResult -Module 'AI' -Applied $applied -Skipped $skipped -Errors $errors)
}

function Undo-AI {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $reverted = Undo-PolicyEntries -Context $Context -ModuleName 'ai' -DryRun:$DryRun
    Remove-RegistryValueSafe -Path $script:AskCopilotBlocked -Name $script:AskCopilotClsid -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent | Out-Null
    Remove-RegistryValueSafe -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name 'ShowCopilotButton' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent | Out-Null
    if (-not $DryRun) {
        Remove-Item -LiteralPath $script:GamingCopilotKey -Recurse -Force -ErrorAction SilentlyContinue
    }
    foreach ($t in (Get-AiTasks -Context $Context)) {
        if (-not $DryRun) { Enable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction SilentlyContinue | Out-Null }
    }
    return (New-FckActionResult -Module 'AI' -Applied $reverted)
}
