# FCKWIN Module: ThirdPartyPrivacy (24H2 BitLocker guard, Chrome/Firefox/Brave/Edge AI, NVIDIA, Dev CLI, VSCode, Adobe, Clipboard Sync)

Set-StrictMode -Version Latest

function Get-ThirdPartyRegEntries {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.thirdPartyPrivacy
    $list = @()

    # 1. Win11 24H2 Automatic BitLocker Device Encryption Prevention (does not block manual BitLocker)
    if ($cfg.preventAutoBitLocker) {
        $list += @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\BitLocker'; Name = 'PreventDeviceEncryption'; Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
    }

    # 2. Clipboard Cloud Sync, Input/Ink/Speech, Find My Device, Wi-Fi Sense, CEIP/SettingSync
    if ($cfg.extraWindowsPrivacy) {
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'AllowCrossDeviceClipboard'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'; Name = 'EnableCdp';                 Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Messaging'; Name = 'AllowMessageSync';       Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKCU:\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy'; Name = 'HasAccepted'; Type = 'DWord'; Value = 0; Undo = 1 }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\InputPersonalization'; Name = 'AllowInputPersonalization'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\TabletPC'; Name = 'PreventHandwritingDataSharing'; Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\TextInput'; Name = 'AllowLinguisticDataCollection'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\FindMyDevice'; Name = 'AllowFindMyDevice'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\default\WiFi\AllowAutoConnectToWiFiSenseHotspots'; Name = 'value'; Type = 'DWord'; Value = 0; Undo = 1 }
        $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\default\WiFi\AllowWiFiHotSpotReporting';           Name = 'value'; Type = 'DWord'; Value = 0; Undo = 1 }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\SQMClient\Windows'; Name = 'CEIPEnable'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync'; Name = 'DisableCredentialsSettingSync'; Type = 'DWord'; Value = 2; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync'; Name = 'DisableApplicationSettingSync'; Type = 'DWord'; Value = 2; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync'; Name = 'DisableSettingSync';            Type = 'DWord'; Value = 2; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync'; Name = 'DisablePersonalizationSettingSync'; Type = 'DWord'; Value = 2; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync'; Name = 'DisableDesktopThemeSettingSync';    Type = 'DWord'; Value = 2; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync'; Name = 'DisableWebBrowserSettingSync';      Type = 'DWord'; Value = 2; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync'; Name = 'DisableStartLayoutSettingSync';     Type = 'DWord'; Value = 2; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync'; Name = 'DisableWindowsSettingSync';         Type = 'DWord'; Value = 2; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\SettingSync'; Name = 'DisableSyncOnPaidNetwork';          Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
    }

    # 3. Browser AI & Telemetry Policies (only applied if browser is installed or Edge policy desired)
    if ($cfg.browserPolicies) {
        if ((Test-Path -LiteralPath 'HKLM:\SOFTWARE\Google\Chrome') -or (Test-Path -LiteralPath 'HKCU:\SOFTWARE\Google\Chrome')) {
            $ch = 'HKLM:\SOFTWARE\Policies\Google\Chrome'
            $list += @{ Path = $ch; Name = 'MetricsReportingEnabled';             Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
            $list += @{ Path = $ch; Name = 'UserFeedbackAllowed';                 Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
            $list += @{ Path = $ch; Name = 'AIModeSettings';                      Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
            $list += @{ Path = $ch; Name = 'GeminiSettings';                      Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
            $list += @{ Path = $ch; Name = 'GenAILocalFoundationalModelSettings'; Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
            $list += @{ Path = $ch; Name = 'HelpMeWriteSettings';                 Type = 'DWord'; Value = 2; Undo = '<RemoveEntry>' }
        }
        if ((Test-Path -LiteralPath 'HKLM:\SOFTWARE\Mozilla\Mozilla Firefox') -or (Test-Path -LiteralPath 'HKLM:\SOFTWARE\WOW6432Node\Mozilla\Mozilla Firefox')) {
            $ff = 'HKLM:\SOFTWARE\Policies\Mozilla\Firefox'
            $list += @{ Path = $ff; Name = 'DisableTelemetry';           Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
            $list += @{ Path = $ff; Name = 'DisableDefaultBrowserAgent'; Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
        }
        if ((Test-Path -LiteralPath 'HKLM:\SOFTWARE\BraveSoftware') -or (Test-Path -LiteralPath 'HKCU:\SOFTWARE\BraveSoftware')) {
            $br = 'HKLM:\SOFTWARE\Policies\BraveSoftware\Brave'
            $list += @{ Path = $br; Name = 'BraveRewardsDisabled'; Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
            $list += @{ Path = $br; Name = 'BraveWalletDisabled';  Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
            $list += @{ Path = $br; Name = 'BraveVPNDisabled';     Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
            $list += @{ Path = $br; Name = 'BraveAIChatEnabled';   Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
            $list += @{ Path = $br; Name = 'BraveNewsDisabled';    Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
        }
    }

    # 4. NVIDIA Telemetry (Safe Registry keys only — never deletes NvTelemetryAPI64.dll)
    if ($cfg.nvidiaTelemetry -and (Test-Path -LiteralPath 'HKLM:\SOFTWARE\NVIDIA Corporation')) {
        $fts = 'HKLM:\SOFTWARE\NVIDIA Corporation\Global\FTS'
        $list += @{ Path = $fts; Name = 'EnableRID44231'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = $fts; Name = 'EnableRID64640'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = $fts; Name = 'EnableRID66610'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Services\nvlddmkm\Global\Startup'; Name = 'SendTelemetryData'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
    }

    # 5. Visual Studio Telemetry
    if ($cfg.devTelemetry) {
        $list += @{ Path = 'HKCU:\Software\Microsoft\VisualStudio\Telemetry'; Name = 'TurnOffSwitch'; Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\VisualStudio\SQM'; Name = 'OptIn';      Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
    }
    return $list
}

function Test-ThirdPartyPrivacy {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.thirdPartyPrivacy
    $items = @()
    foreach ($e in (Get-ThirdPartyRegEntries -Context $Context)) {
        $cur = Get-RegistryValueSafe -Path $e.Path -Name $e.Name
        if (-not $cur.Exists -or ([string]$cur.Value -ne [string]$e.Value)) {
            $items += "ThirdPartyPrivacy $($e.Path)\$($e.Name) != $($e.Value)"
        }
    }
    if ($cfg.devTelemetry) {
        foreach ($envName in @('DOTNET_CLI_TELEMETRY_OPTOUT', 'NEXT_TELEMETRY_DISABLED', 'NUXT_TELEMETRY_DISABLED', 'ASTRO_TELEMETRY_DISABLED')) {
            if ([Environment]::GetEnvironmentVariable($envName, 'Machine') -ne '1') {
                $items += "Machine Env $envName != 1"
            }
        }
    }
    if ($cfg.nvidiaTelemetry) {
        $nv = Get-ServiceStartModeSafe -Name 'NvTelemetryContainer'
        if ($nv -and $nv -ne 'Disabled') { $items += "Service NvTelemetryContainer is $nv" }
    }
    if ($cfg.adobeTelemetry) {
        $ad = Get-ServiceStartModeSafe -Name 'AdobeARMservice'
        if ($ad -and $ad -ne 'Disabled') { $items += "Service AdobeARMservice is $ad" }
    }
    return (New-FckAuditResult -Module 'ThirdPartyPrivacy' -Items $items)
}

function Invoke-ThirdPartyPrivacy {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.thirdPartyPrivacy
    $applied = 0; $skipped = 0

    foreach ($e in (Get-ThirdPartyRegEntries -Context $Context)) {
        $cur = Get-RegistryValueSafe -Path $e.Path -Name $e.Name
        if ($cur.Exists -and ([string]$cur.Value -eq [string]$e.Value)) { $skipped++; continue }
        Set-RegistryValueSafe -Path $e.Path -Name $e.Name -Type $e.Type -Value $e.Value -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }

    if ($cfg.devTelemetry) {
        foreach ($envName in @('DOTNET_CLI_TELEMETRY_OPTOUT', 'NEXT_TELEMETRY_DISABLED', 'NUXT_TELEMETRY_DISABLED', 'ASTRO_TELEMETRY_DISABLED')) {
            if ([Environment]::GetEnvironmentVariable($envName, 'Machine') -ne '1') {
                if ($DryRun) {
                    Write-FckLog -Level 'DRYRUN' -Message "SET ENV Machine $envName = 1" -LogFile $Context.LogFile -Silent:$Context.Silent
                } else {
                    [Environment]::SetEnvironmentVariable($envName, '1', 'Machine')
                    Write-FckLog -Level 'APPLY' -Message "SET ENV Machine $envName = 1" -LogFile $Context.LogFile -Silent:$Context.Silent
                }
                $applied++
            }
        }
        $vscPath = Join-Path $env:APPDATA 'Code\User\settings.json'
        if (Test-Path -LiteralPath $vscPath) {
            try {
                $obj = Read-JsoncFile -Path $vscPath
                $changed = $false
                foreach ($k in @('telemetry.enableTelemetry', 'telemetry.enableCrashReporter', 'workbench.enableExperiments')) {
                    if (-not ($obj.PSObject.Properties[$k] -and $obj.$k -eq $false)) {
                        $obj | Add-Member -MemberType NoteProperty -Name $k -Value $false -Force
                        $changed = $true
                    }
                }
                if ($changed) {
                    if ($DryRun) {
                        Write-FckLog -Level 'DRYRUN' -Message "PATCH VS Code telemetry off in $vscPath (backup: $vscPath.fckwin.bak)" -LogFile $Context.LogFile -Silent:$Context.Silent
                    } else {
                        $bakPath = "$vscPath.fckwin.bak"
                        if (-not (Test-Path -LiteralPath $bakPath)) {
                            [System.IO.File]::Copy($vscPath, $bakPath, $false)
                        }
                        Write-Utf8NoBom -Path $vscPath -Content ($obj | ConvertTo-Json -Depth 10)
                        Write-FckLog -Level 'APPLY' -Message "PATCH VS Code telemetry off in $vscPath" -LogFile $Context.LogFile -Silent:$Context.Silent
                    }
                    $applied++
                }
            } catch {
                Write-FckLog -Level 'WARN' -Message "Failed to parse VS Code settings.json ($vscPath): $($_.Exception.Message)" -LogFile $Context.LogFile -Silent:$Context.Silent
            }
        }
    }

    if ($cfg.nvidiaTelemetry) {
        if (Set-ServiceStartModeSafe -Name 'NvTelemetryContainer' -StartType 'Disabled' -StopIfDisabling -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) { $applied++ }
        foreach ($tk in (Get-ScheduledTask -TaskName 'NvTm*' -ErrorAction SilentlyContinue | Where-Object { $_.State -ne 'Disabled' })) {
            if ($DryRun) { Write-FckLog -Level 'DRYRUN' -Message "DISABLE TASK $($tk.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent }
            else { Disable-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction SilentlyContinue | Out-Null }
            $applied++
        }
    }
    if ($cfg.adobeTelemetry) {
        if (Set-ServiceStartModeSafe -Name 'AdobeARMservice' -StartType 'Disabled' -StopIfDisabling -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) { $applied++ }
        foreach ($tk in (Get-ScheduledTask -TaskName 'Adobe Acrobat Update Task*' -ErrorAction SilentlyContinue | Where-Object { $_.State -ne 'Disabled' })) {
            if ($DryRun) { Write-FckLog -Level 'DRYRUN' -Message "DISABLE TASK $($tk.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent }
            else { Disable-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction SilentlyContinue | Out-Null }
            $applied++
        }
    }
    return (New-FckActionResult -Module 'ThirdPartyPrivacy' -Applied $applied -Skipped $skipped)
}

function Undo-ThirdPartyPrivacy {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $reverted = 0
    foreach ($e in (Get-ThirdPartyRegEntries -Context $Context)) {
        if ($e.Undo -eq '<RemoveEntry>') {
            if (Remove-RegistryValueSafe -Path $e.Path -Name $e.Name -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) { $reverted++ }
        } else {
            Set-RegistryValueSafe -Path $e.Path -Name $e.Name -Type $e.Type -Value $e.Undo -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
            $reverted++
        }
    }
    foreach ($envName in @('DOTNET_CLI_TELEMETRY_OPTOUT', 'NEXT_TELEMETRY_DISABLED', 'NUXT_TELEMETRY_DISABLED', 'ASTRO_TELEMETRY_DISABLED')) {
        if (-not $DryRun) { [Environment]::SetEnvironmentVariable($envName, $null, 'Machine') }
    }
    Set-ServiceStartModeSafe -Name 'NvTelemetryContainer' -StartType 'Automatic' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent | Out-Null
    Set-ServiceStartModeSafe -Name 'AdobeARMservice' -StartType 'Automatic' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent | Out-Null
    return (New-FckActionResult -Module 'ThirdPartyPrivacy' -Applied $reverted)
}
