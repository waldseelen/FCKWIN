# FCKWIN Module: WindowsUpdate (Pin Feature Release, 365d deferral, AUOptions=2, NoAutoReboot, NoDrivers, NoMU)

Set-StrictMode -Version Latest

function Get-WuDesiredEntries {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.windowsUpdate
    $wuPath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $auPath = "$wuPath\AU"
    $list = @()

    # Keep Store & security updates healthy; notify before download/install (safer than NoAutoUpdate=1)
    $list += @{ Path = $auPath; Name = 'AUOptions'; Type = 'DWord'; Value = 2; Scope = 'Machine'; Gpedit = $true }
    $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'; Name = 'DODownloadMode'; Type = 'DWord'; Value = 0; Scope = 'Machine'; Gpedit = $true }
    $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\PreviewBuilds'; Name = 'AllowBuildPreview'; Type = 'DWord'; Value = 0; Scope = 'Machine'; Gpedit = $true }
    $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\PreviewBuilds'; Name = 'EnableConfigFlighting'; Type = 'DWord'; Value = 0; Scope = 'Machine'; Gpedit = $true }
    $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\WindowsSelfHost\UI\Visibility'; Name = 'HideInsiderPage'; Type = 'DWord'; Value = 1; Scope = 'Machine'; Gpedit = $false }
    $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'; Name = 'IsContinuousInnovationOptedIn'; Type = 'DWord'; Value = 0; Scope = 'Machine'; Gpedit = $false }
    $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'; Name = 'HideMCTLink'; Type = 'DWord'; Value = 1; Scope = 'Machine'; Gpedit = $false }
    $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata'; Name = 'PreventDeviceMetadataFromNetwork'; Type = 'DWord'; Value = 1; Scope = 'Machine'; Gpedit = $true }

    if ($cfg.pinFeatureRelease -and $Context.OsInfo.DisplayVersion -ne 'Unknown') {
        $list += @{ Path = $wuPath; Name = 'TargetReleaseVersion';     Type = 'DWord';  Value = 1;                              Scope = 'Machine'; Gpedit = $true }
        $list += @{ Path = $wuPath; Name = 'ProductVersion';           Type = 'String'; Value = $Context.OsInfo.ProductName;    Scope = 'Machine'; Gpedit = $true }
        $list += @{ Path = $wuPath; Name = 'TargetReleaseVersionInfo'; Type = 'String'; Value = $Context.OsInfo.DisplayVersion; Scope = 'Machine'; Gpedit = $true }
    }
    if ($cfg.deferFeatureDays -gt 0) {
        $list += @{ Path = $wuPath; Name = 'DeferFeatureUpdates';            Type = 'DWord'; Value = 1;                       Scope = 'Machine'; Gpedit = $true }
        $list += @{ Path = $wuPath; Name = 'DeferFeatureUpdatesPeriodInDays'; Type = 'DWord'; Value = [int]$cfg.deferFeatureDays; Scope = 'Machine'; Gpedit = $true }
    }
    if ($cfg.noAutoReboot) {
        $list += @{ Path = $auPath; Name = 'NoAutoRebootWithLoggedOnUsers'; Type = 'DWord'; Value = 1; Scope = 'Machine'; Gpedit = $true }
        $list += @{ Path = $auPath; Name = 'AUPowerManagement';             Type = 'DWord'; Value = 0; Scope = 'Machine'; Gpedit = $true }
    }
    if ($cfg.excludeDrivers) {
        $list += @{ Path = $wuPath; Name = 'ExcludeWUDriversInQualityUpdate'; Type = 'DWord'; Value = 1; Scope = 'Machine'; Gpedit = $true }
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DriverSearching'; Name = 'DriverUpdateWizardWuSearchEnabled'; Type = 'DWord'; Value = 0; Scope = 'Machine'; Gpedit = $true }
    }
    if ($cfg.disableOtherMsProducts) {
        $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'; Name = 'AllowMUUpdateService'; Type = 'DWord'; Value = 0; Scope = 'Machine'; Gpedit = $false }
    }
    return $list
}

function Test-WindowsUpdate {
    param([Parameter(Mandatory)]$Context)
    $items = @()
    foreach ($e in (Get-WuDesiredEntries -Context $Context)) {
        $cur = Get-RegistryValueSafe -Path $e.Path -Name $e.Name
        if (-not $cur.Exists -or ([string]$cur.Value -ne [string]$e.Value)) {
            $items += "WU Policy $($e.Path)\$($e.Name) != $($e.Value)"
        }
    }
    return (New-FckAuditResult -Module 'WindowsUpdate' -Items $items)
}

function Invoke-WindowsUpdate {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $applied = 0; $skipped = 0
    $entries = Get-WuDesiredEntries -Context $Context
    $polSyncList = @()

    foreach ($e in $entries) {
        $cur = Get-RegistryValueSafe -Path $e.Path -Name $e.Name
        if ($cur.Exists -and ([string]$cur.Value -eq [string]$e.Value)) {
            $skipped++
            continue
        }
        Set-RegistryValueSafe -Path $e.Path -Name $e.Name -Type $e.Type -Value $e.Value -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
        if ($e.Gpedit) {
            $polSyncList += [PSCustomObject]@{ scope = $e.Scope; path = $e.Path; name = $e.Name; type = $e.Type; value = $e.Value; gpeditSync = $true }
        }
    }
    if ($polSyncList.Count -gt 0) {
        Sync-GpeditPolicies -Context $Context -Entries $polSyncList -DryRun:$DryRun
    }
    return (New-FckActionResult -Module 'WindowsUpdate' -Applied $applied -Skipped $skipped)
}

function Undo-WindowsUpdate {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $reverted = 0
    $entries = Get-WuDesiredEntries -Context $Context
    $polSyncList = @()

    foreach ($e in $entries) {
        if ($e.Name -eq 'AllowMUUpdateService') {
            Set-RegistryValueSafe -Path $e.Path -Name $e.Name -Type 'DWord' -Value 1 -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
            $reverted++
        } else {
            if (Remove-RegistryValueSafe -Path $e.Path -Name $e.Name -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
                $reverted++
            }
        }
        if ($e.Gpedit) {
            $polSyncList += [PSCustomObject]@{ scope = $e.Scope; path = $e.Path; name = $e.Name; type = $e.Type; value = $e.Value; gpeditSync = $true }
        }
    }
    if ($polSyncList.Count -gt 0) {
        Sync-GpeditPolicies -Context $Context -Entries $polSyncList -Remove -DryRun:$DryRun
    }
    return (New-FckActionResult -Module 'WindowsUpdate' -Applied $reverted)
}
