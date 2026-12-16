function Get-FckActions($Context) {
    $descriptions = @{
        edge_hide_fre = 'Hide Edge first-run prompts'
        edge_bg_mode = 'Stop Edge background mode after closing the browser'
        edge_startup_boost = 'Disable Edge startup boost. Launch may take longer'
        ai_copilot_policy_cu = 'Turn off Windows Copilot for this account'
        ai_copilot_policy_lm = 'Turn off Windows Copilot for all users'
        ai_data_analysis = 'Disable Windows AI activity analysis'
        ai_snapshots = 'Turn off Recall snapshot saving'
        ai_notepad = 'Disable Notepad AI features'
        ai_paint_image_creator = 'Disable Paint Image Creator'
        onedrive_kfm_block = 'Block new OneDrive known-folder opt-ins. Existing files stay in place'
        teams_disable_install = 'Prevent automatic Teams installation'
        ads_search_bing = 'Suppress search box suggestions'
        ads_scoobe = 'Hide finish-setting-up reminders'
        ads_sync_provider = 'Hide Explorer sync provider notifications'
        ads_start_acct_notif = 'Hide Start account reminders'
        ads_start_track_docs = 'Stop tracking recent documents for Start'
        ads_spotlight_welcome = 'Suppress the Windows welcome experience'
        tel_activity_feed = 'Turn off activity feed'
        tel_publish_activities = 'Stop publishing user activities'
        tel_upload_activities = 'Stop uploading user activities'
        tel_advertising_id_policy = 'Disable advertising ID by policy'
        tel_tailored_exp = 'Stop tailored experiences using diagnostic data'
        HideFileExt = 'Show known file extensions'
        Hidden = 'Show hidden files'
        LaunchTo = 'Open Explorer at This PC'
        TaskbarEndTask = 'Show End task on the taskbar'
        ShowTaskViewButton = 'Hide Task View on the taskbar'
        AllowCrossDeviceClipboard = 'Disable cross-device clipboard sync'
        AllowMessageSync = 'Disable message sync'
        AllowInputPersonalization = 'Disable input personalization'
        HiberbootEnabled = 'Disable Fast Startup. Boot may take longer'
        AutoGameModeEnabled = 'Enable Windows Game Mode'
        NoAutoRebootWithLoggedOnUsers = 'Request no automatic update restart while signed in'
        ExcludeWUDriversInQualityUpdate = 'Exclude drivers from quality updates. Manage driver updates separately'
        edge_sidebar = 'Hide the Edge sidebar and all sidebar apps'
        edge_personalization = 'Stop Edge sending browsing data to Microsoft to personalize ads, search and news'
        edge_shopping = 'Turn off Edge shopping features. Price comparison and coupon prompts stop'
        ads_spotlight_features_user = 'Turn off Windows Spotlight for this account. Rotating lock screen pictures and tips stop'
        ads_third_party_sugg_user = 'Stop suggestions for third-party apps and content in Windows Spotlight'
        ads_consumer_features = 'Stop promoted app installs and Start suggestions. Enterprise and Education editions only'
        ads_cloud_optimized = 'Stop cloud-chosen default taskbar and Start content'
        ads_consumer_account_state = 'Stop Microsoft account based promotional content in Windows'
        ads_soft_landing = 'Stop Windows tips popups. Enterprise and Education editions only'
        ads_online_tips = 'Stop online tips and help content in Settings'
        ads_ws_cloud_search = 'Stop Windows Search from searching OneDrive, Outlook and other cloud accounts'
        ads_ws_dyn_content = 'Turn off search highlights in the taskbar search box'
        ads_bing_search_cu = 'Turn off Bing web results in Start search for this account'
        ads_hide_rec_sites = 'Hide recommended websites in Start (Windows 11)'
        ads_dsh_widgets_lock = 'Turn off widgets on the lock screen. Lock screen weather and news disappear'
        AllowNewsAndInterests = 'Turn off Widgets and news on the taskbar. The widgets board becomes unavailable'
        ai_click_to_do = 'Turn off Click to Do screen text and image actions (Copilot+ PCs). Not supported on Home'
        ai_settings_agent = 'Turn off the AI agent in Settings search. Classic search remains. Not supported on Home'
        ai_paint_cocreator = 'Disable Paint Cocreator'
        ai_paint_gen_fill = 'Disable Paint generative fill'
        ai_app_privacy_sysmodels = 'Block Store apps from using on-device Windows AI models. Their AI features stop working'
        tel_allow_telemetry = 'Minimize diagnostic data. Only Enterprise and Education can turn it off fully. Optional data stays off'
        tel_feedback_notif = 'Stop Windows asking for feedback with notifications'
        tel_siuf_period = 'Set feedback frequency to never for this account'
        CEIPEnable = 'Opt out of the Customer Experience Improvement Program'
        tel_appcompat_ait = 'Turn off application usage telemetry'
        tel_appcompat_inv = 'Turn off the program inventory collector'
        tel_wer_no_add = 'Automatically decline Microsoft requests for extra error report data'
        tel_limit_diag_log = 'Block extra diagnostic log collection by Microsoft'
        tel_limit_dump = 'Limit crash dumps sent to Microsoft to small kernel or user-mode dumps'
    }
    # The catalog must not depend on profile flags: build entries from a copy with every switch on.
    $full = $Context.PSObject.Copy()
    $full.Profile = $Context.Profile | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    foreach ($mod in $full.Profile.modules.psobject.Properties) {
        foreach ($flag in $mod.Value.psobject.Properties) { if ($flag.Value -is [bool]) { $flag.Value = $true } }
    }
    # A corrupt Registry.pol makes pin state unknown; Undo then refuses rather than guessing.
    $pinned = try { Get-FckPinnedSet } catch { if ($_.Exception.Data['code'] -ne 'POL_PARSE') { throw }; $null }
    $seen = @{}
    foreach ($m in $ModuleRegistry) {
        $entries = switch ($m.Key) {
            'shellUX' { Get-ShellUxEntries $full }
            'thirdPartyPrivacy' { Get-ThirdPartyRegEntries $full }
            'windowsUpdate' { Get-WuDesiredEntries $full }
            'performance' { Get-PerformanceRegEntries $full }
            default { $Context.Policies.entries | Where-Object { $_.module -eq $m.Key } }
        }
        foreach ($e in $entries) {
            $id = if ($e -is [hashtable]) { $e.Name } else { $e.id }
            if (!$descriptions.ContainsKey($id)) { continue }
            if ($seen.ContainsKey($id) -or $seen.ContainsKey("$($e.Path)|$($e.Name)") -or $e.type -ne 'DWord' -or
                # CultureInvariant: tr-TR case folding maps 'I' to dotless 'ı' and would fail open.
                ![regex]::IsMatch($e.path, '^HK(CU|LM):\\(SOFTWARE|SYSTEM)\\', 'IgnoreCase, CultureInvariant') -or
                [regex]::IsMatch($e.path, 'Defender|BitLocker|EdgeUpdate|\\Services\\|\\FCKWIN\\', 'IgnoreCase, CultureInvariant') -or
                $e.value -isnot [ValueType] -or $e.value -notin 0,1,2) {
                Stop-Fck INVALID_ACTION $id
            }
            $seen[$id] = $true; $seen["$($e.Path)|$($e.Name)"] = $true
            $machine = $e.path.StartsWith('HKLM:\')
            $risk = if ($m.Key -in 'windowsUpdate','oneDrive') { 'High' }
                    elseif ($machine) { 'Medium' } else { 'Low' }
            [pscustomobject]@{
                Id=$id; Module=$m.Name; Path=$e.Path; Name=$e.Name
                Target=[pscustomobject]@{Kind='DWord'; Data=[int]$e.Value}
                Impact=$descriptions[$id]; Risk=$risk
                Scope=$(if ($machine) { 'Machine/Admin' } else { 'Current user' })
                # HKCU\Software\Policies is read-only for a standard token.
                NeedsAdmin=($machine -or $e.Path.IndexOf('\Policies\', [StringComparison]::OrdinalIgnoreCase) -ge 0)
                Pinned=$(if ($null -eq $pinned) { 'Unknown' } elseif ($pinned.Contains("$($e.Path)|$($e.Name)")) { 'Yes' } else { 'No' })
            }
        }
    }
    if ($seen.Count -ne 2 * $descriptions.Count) {
        Stop-Fck INCOMPLETE_CATALOG (($descriptions.Keys | Where-Object { !$seen.ContainsKey($_) }) -join ', ')
    }
    Get-FckServiceActions $Context
    Get-FckTemplateServiceActions $Context
    Get-FckTaskActions $Context
}

function Show-FckAction($Item, [switch]$Restore, [switch]$History) {
    $unreadable = $false
    try { $record = Read-FckJournal $Item }
    catch {
        if ($_.Exception.Data['code'] -ne 'BAD_JOURNAL') { throw }
        $record = $null; $unreadable = $true
    }
    if ($History -and !$record -and !$unreadable) { return }
    $current = Read-FckValue $Item
    $status = if ($unreadable) { 'Backup unreadable (use -Forget)' }
              elseif ($record) { "$($record.Status) $($record.StartedUtc)" } else { 'No backup' }
    Write-Host "[$($Item.Module)/$($Item.Id)] $($Item.Impact)"
    Write-Host "  $($Item.Path)\$($Item.Name) | $($Item.Scope) | $($Item.Risk) | $status"
    $pin = @{ Yes = ' | Pinned by local Group Policy: Undo would not last'; Unknown = ' | Registry.pol unreadable'; No = '' }
    Write-Host "  Current $($current.Kind) [$($current.Data)] | $(if ($Item.PSObject.Properties['Service']) { 'Service start type' } elseif ($Item.PSObject.Properties['TaskPath']) { 'Scheduled task enabled state' } else { 'Registry value restore only' })$($pin[[string]$Item.Pinned])"
    if (!$History) { Write-Host "  $(Invoke-FckTransaction $Item -Restore:$Restore -Preview)" }
}

function Get-FckPackages($Context) {
    $catalog = $Context.AppsBlacklist
    $patterns = @($catalog.categories.psobject.Properties | ForEach-Object { $_.Value })
    foreach ($pkg in Get-AppxPackage -ErrorAction Stop) {
        if ($pkg.IsFramework -or $pkg.NonRemovable -or $pkg.IsResourcePackage) { continue }
        if (Test-IsProtectedAppx $pkg.Name $catalog.protected) { continue }
        if ($patterns -contains $pkg.Name) { $pkg.PackageFullName }
    }
}

function Invoke-FckPackage($Context, $Package, [switch]$Execute) {
    $matchesFound = @(Get-FckPackages $Context | Where-Object { $_ -ceq $Package })
    if ($matchesFound.Count -ne 1) { Stop-Fck PACKAGE_NOT_AVAILABLE $Package }
    Write-Host "HIGH | Remove $Package for this user only. App data may be lost. No Undo. Store reinstall may be unavailable."
    if (!$Execute) { return }
    Confirm-FckChange $Package
    Remove-AppxPackage -Package $Package -ErrorAction Stop
    if (Get-AppxPackage -ErrorAction Stop | Where-Object { $_.PackageFullName -eq $Package }) {
        Stop-Fck VERIFY_FAILED $Package
    }
    Write-Host 'Verified absent for the current user.'
}
