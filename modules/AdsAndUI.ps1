# FCKWIN Module: AdsAndUI (ContentDeliveryManager, SCOOBE, Spotlight, Start Bing, Default User persistence)

Set-StrictMode -Version Latest

$script:CdmPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
$script:CdmZeroKeys = @(
    'ContentDeliveryAllowed',
    'FeatureManagementEnabled',
    'OemPreInstalledAppsEnabled',
    'PreInstalledAppsEnabled',
    'PreInstalledAppsEverEnabled',
    'SilentInstalledAppsEnabled',
    'SoftLandingEnabled',
    'SubscribedContentEnabled',
    'SystemPaneSuggestionsEnabled',
    'RotatingLockScreenEnabled',
    'RotatingLockScreenOverlayEnabled',
    'SubscribedContent-310093Enabled',
    'SubscribedContent-338387Enabled',
    'SubscribedContent-338388Enabled',
    'SubscribedContent-338389Enabled',
    'SubscribedContent-338393Enabled',
    'SubscribedContent-353694Enabled',
    'SubscribedContent-353696Enabled',
    'SubscribedContent-353698Enabled'
)

function Test-AdsAndUI {
    param([Parameter(Mandatory)]$Context)
    $items = @()
    $items += Test-PolicyEntries -Context $Context -ModuleName 'adsAndUI'

    foreach ($k in $script:CdmZeroKeys) {
        $cur = Get-RegistryValueSafe -Path $script:CdmPath -Name $k
        if ($cur.Exists -and ([int]$cur.Value -ne 0)) {
            $items += "ContentDeliveryManager\$k = $($cur.Value) (target: 0)"
        }
    }
    return (New-FckAuditResult -Module 'AdsAndUI' -Items $items)
}

function Invoke-AdsAndUI {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.adsAndUI
    $applied = 0; $skipped = 0; $errors = @()

    $polRes = Invoke-PolicyEntries -Context $Context -ModuleName 'adsAndUI' -DryRun:$DryRun
    $applied += $polRes.Applied; $skipped += $polRes.Skipped

    foreach ($k in $script:CdmZeroKeys) {
        $cur = Get-RegistryValueSafe -Path $script:CdmPath -Name $k
        if ($cur.Exists -and ([int]$cur.Value -eq 0)) {
            $skipped++
            continue
        }
        Set-RegistryValueSafe -Path $script:CdmPath -Name $k -Type 'DWord' -Value 0 -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }

    # Suppress account & backup toast nags (idempotent)
    foreach ($toast in @('Windows.SystemToast.Suggested', 'Windows.SystemToast.BackupReminder')) {
        $tPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\$toast"
        $cur = Get-RegistryValueSafe -Path $tPath -Name 'Enabled'
        if ($cur.Exists -and ([int]$cur.Value -eq 0)) { $skipped++; continue }
        Set-RegistryValueSafe -Path $tPath -Name 'Enabled' -Type 'DWord' -Value 0 -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }

    # Remove feedback frequency timer + Desktop Spotlight icon if present
    Remove-RegistryValueSafe -Path 'HKCU:\Software\Microsoft\Siuf\Rules' -Name 'PeriodInNanoSeconds' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent | Out-Null
    Remove-RegistryValueSafe -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel' -Name '{2cc5ca98-6485-489a-920e-b3e88a6ccce3}' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent | Out-Null

    # Apply HKCU Ads/CDM/SCOOBE defaults to Default User hive only when module actually changed state (avoids mount/unload churn)
    if ($cfg.applyToDefaultUser -and $applied -gt 0) {
        $cdmKeys = $script:CdmZeroKeys
        Invoke-WithDefaultUserHive -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent -Action {
            param($psRoot)
            $defCdm = "$psRoot\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
            foreach ($k in $cdmKeys) {
                Set-RegistryValueSafe -Path $defCdm -Name $k -Type 'DWord' -Value 0
            }
            Set-RegistryValueSafe -Path "$psRoot\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement" -Name 'ScoobeSystemSettingEnabled' -Type 'DWord' -Value 0
            Set-RegistryValueSafe -Path "$psRoot\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name 'ShowSyncProviderNotifications' -Type 'DWord' -Value 0
            Set-RegistryValueSafe -Path "$psRoot\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name 'Start_IrisRecommendations' -Type 'DWord' -Value 0
            Set-RegistryValueSafe -Path "$psRoot\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name 'Start_AccountNotifications' -Type 'DWord' -Value 0
            Set-RegistryValueSafe -Path "$psRoot\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name 'Start_TrackProgs' -Type 'DWord' -Value 0
            Set-RegistryValueSafe -Path "$psRoot\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced" -Name 'Start_TrackDocs' -Type 'DWord' -Value 0
        }
    }

    return (New-FckActionResult -Module 'AdsAndUI' -Applied $applied -Skipped $skipped -Errors $errors)
}

function Undo-AdsAndUI {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $reverted = Undo-PolicyEntries -Context $Context -ModuleName 'adsAndUI' -DryRun:$DryRun
    foreach ($k in @('ContentDeliveryAllowed', 'SubscribedContentEnabled', 'SoftLandingEnabled', 'SystemPaneSuggestionsEnabled')) {
        Set-RegistryValueSafe -Path $script:CdmPath -Name $k -Type 'DWord' -Value 1 -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $reverted++
    }
    return (New-FckActionResult -Module 'AdsAndUI' -Applied $reverted)
}
