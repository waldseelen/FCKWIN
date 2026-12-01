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

function Test-AI {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.ai
    $items = @()
    $items += Test-PolicyEntries -Context $Context -ModuleName 'ai'

    if ($cfg.disableRecallFeature -and (Test-RecallEnabled)) {
        $items += 'Windows Optional Feature [Recall] is Enabled'
    }
    $wsai = Get-ServiceStartModeSafe -Name 'WSAIFabricSvc'
    if ($wsai -and $wsai -eq 'Automatic') {
        $items += 'Service WSAIFabricSvc is Automatic (target: Manual)'
    }
    if ($cfg.disableGamingCopilot) {
        $gc = Get-RegistryValueSafe -Path $script:GamingCopilotKey -Name 'ActivationType'
        if (-not $gc.Exists -or ([uint32]$gc.Value -ne [uint32]4294967295)) {
            $items += 'Gaming Copilot ActivatableClassId not blocked'
        }
    }
    $blk = Get-RegistryValueSafe -Path $script:AskCopilotBlocked -Name $script:AskCopilotClsid
    if (-not $blk.Exists) {
        $items += 'Ask Copilot context menu shell extension not blocked'
    }
    foreach ($t in (Get-AiTasks -Context $Context | Where-Object { $_.State -ne 'Disabled' })) {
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

    # Block Ask Copilot context menu & taskbar pin
    $blk = Get-RegistryValueSafe -Path $script:AskCopilotBlocked -Name $script:AskCopilotClsid
    if (-not $blk.Exists) {
        Set-RegistryValueSafe -Path $script:AskCopilotBlocked -Name $script:AskCopilotClsid -Type 'String' -Value 'Ask Copilot' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }
    Set-RegistryValueSafe -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -Name 'ShowCopilotButton' -Type 'DWord' -Value 0 -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
    Set-RegistryValueSafe -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Taskband\AuxilliaryPins' -Name 'CopilotPWAPin' -Type 'DWord' -Value 0 -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
    Set-RegistryValueSafe -Path 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Taskband\AuxilliaryPins' -Name 'RecallPin' -Type 'DWord' -Value 0 -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent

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

    # Set WSAIFabricSvc to Manual (Bloatynosy safe pattern — never sc delete)
    if (Set-ServiceStartModeSafe -Name 'WSAIFabricSvc' -StartType 'Manual' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
        $applied++
    }

    # Disable Recall & WindowsAI scheduled tasks
    foreach ($t in (Get-AiTasks -Context $Context | Where-Object { $_.State -ne 'Disabled' })) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "DISABLE TASK $($t.TaskPath)$($t.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction SilentlyContinue | Out-Null
            Write-FckLog -Level 'APPLY' -Message "DISABLE TASK $($t.TaskPath)$($t.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
        }
        $applied++
    }

    # Block Gaming Copilot WinRT activation (ReviOS technique)
    if ($cfg.disableGamingCopilot) {
        $gc = Get-RegistryValueSafe -Path $script:GamingCopilotKey -Name 'ActivationType'
        if (-not $gc.Exists -or ([uint32]$gc.Value -ne [uint32]4294967295)) {
            if ($DryRun) {
                Write-FckLog -Level 'DRYRUN' -Message "BLOCK Gaming Copilot WinRT: $script:GamingCopilotKey" -LogFile $Context.LogFile -Silent:$Context.Silent
            } else {
                Set-RegistryValueSafe -Path $script:GamingCopilotKey -Name 'ActivationType' -Type 'DWord' -Value -1
                Set-RegistryValueSafe -Path $script:GamingCopilotKey -Name 'Server' -Type 'String' -Value ''
            }
            $applied++
        }
    }

    # Patch IntegratedServicesRegionPolicySet.json for Copilot & Recall
    if (Test-Path -LiteralPath $script:AiIsrpsPath) {
        try {
            $raw = [System.IO.File]::ReadAllText($script:AiIsrpsPath, [System.Text.Encoding]::UTF8)
            $json = $raw | ConvertFrom-Json
            $changed = $false
            foreach ($p in $json.policies) {
                $c = [string]$p.'$comment'
                if (($c -like '*CoPilot*' -or $c -like '*Manage Recall*') -and $p.defaultState -ne 'disabled') {
                    $p.defaultState = 'disabled'
                    $changed = $true
                }
            }
            if ($changed) {
                if ($DryRun) {
                    Write-FckLog -Level 'DRYRUN' -Message "PATCH $script:AiIsrpsPath Copilot/Recall -> disabled" -LogFile $Context.LogFile -Silent:$Context.Silent
                } else {
                    Invoke-NativeSafe -FilePath 'takeown.exe' -ArgumentList @('/f', $script:AiIsrpsPath, '/a') | Out-Null
                    Invoke-NativeSafe -FilePath 'icacls.exe' -ArgumentList @($script:AiIsrpsPath, '/grant', '*S-1-5-32-544:F') | Out-Null
                    Write-Utf8NoBom -Path $script:AiIsrpsPath -Content ($json | ConvertTo-Json -Depth 9)
                }
                $applied++
            }
        } catch {
            $errors += "ISRPS AI patch warning: $($_.Exception.Message)"
        }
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
