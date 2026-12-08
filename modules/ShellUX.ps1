# FCKWIN Module: ShellUX (Classic Context Menu, Taskbar End Task, Explorer/Settings Polish, Mouse/StickyKeys)

Set-StrictMode -Version Latest

$script:ClassicMenuClsid = 'HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}'
$script:GalleryClsid     = 'HKCU:\Software\Classes\CLSID\{e88865ea-0e1c-4e20-9aa6-edcd0212c87c}'
$script:HomeClsid        = 'HKCU:\Software\Classes\CLSID\{f874310e-b6b7-47dc-bc84-b9e6b38f5903}'
$script:AdvPath          = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'

function Get-ShellUxEntries {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.shellUX
    $list = @()

    if ($cfg.taskbarEndTask) {
        $list += @{ Path = "$script:AdvPath\TaskbarDeveloperSettings"; Name = 'TaskbarEndTask'; Type = 'DWord'; Value = 1; Undo = '<RemoveEntry>' }
    }
    if ($cfg.explorerPowerDefaults) {
        $list += @{ Path = $script:AdvPath; Name = 'HideFileExt'; Type = 'DWord'; Value = 0; Undo = 1 }
        $list += @{ Path = $script:AdvPath; Name = 'Hidden';      Type = 'DWord'; Value = 1; Undo = 2 }
        $list += @{ Path = $script:AdvPath; Name = 'LaunchTo';    Type = 'DWord'; Value = 1; Undo = 2 }
    }
    if ($cfg.hideExplorerHomeAndGallery) {
        $list += @{ Path = $script:GalleryClsid; Name = 'System.IsPinnedToNameSpaceTree'; Type = 'DWord'; Value = 0; Undo = 1 }
        $list += @{ Path = $script:HomeClsid;    Name = 'System.IsPinnedToNameSpaceTree'; Type = 'DWord'; Value = 0; Undo = 1 }
    }
    if ($cfg.hideSettingsHomePage) {
        $visVal = if ($Context.Profile.modules.ai.enabled) { 'hide:home;aicomponents' } else { 'hide:home' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'; Name = 'SettingsPageVisibility'; Type = 'String'; Value = $visVal; Undo = '<RemoveEntry>' }
    }
    if ($cfg.cleanTaskbarClutter) {
        $list += @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh'; Name = 'AllowNewsAndInterests'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = $script:AdvPath; Name = 'ShowTaskViewButton'; Type = 'DWord'; Value = 0; Undo = 1 }
        $list += @{ Path = $script:AdvPath; Name = 'TaskbarMn';          Type = 'DWord'; Value = 0; Undo = 1 }
        $list += @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search'; Name = 'SearchboxTaskbarMode'; Type = 'DWord'; Value = 0; Undo = 2 }
    }
    if ($cfg.disableStickyKeysAndMouseAccel) {
        $list += @{ Path = 'HKCU:\Control Panel\Accessibility\StickyKeys'; Name = 'Flags'; Type = 'String'; Value = '506'; Undo = '510' }
        $list += @{ Path = 'HKCU:\Control Panel\Mouse'; Name = 'MouseSpeed';      Type = 'String'; Value = '0'; Undo = '1' }
        $list += @{ Path = 'HKCU:\Control Panel\Mouse'; Name = 'MouseThreshold1'; Type = 'String'; Value = '0'; Undo = '6' }
        $list += @{ Path = 'HKCU:\Control Panel\Mouse'; Name = 'MouseThreshold2'; Type = 'String'; Value = '0'; Undo = '10' }
    }
    if ($cfg.powerUserPolish) {
        $list += @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'; Name = 'LongPathsEnabled'; Type = 'DWord'; Value = 1; Undo = 0 }
        $list += @{ Path = $script:AdvPath; Name = 'MultiTaskingAltTabFilter'; Type = 'DWord'; Value = 3; Undo = 0 }
        $list += @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize'; Name = 'Startupdelayinmsec'; Type = 'DWord'; Value = 0; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\NamingTemplates'; Name = 'ShortcutNameTemplate'; Type = 'String'; Value = '%s.lnk'; Undo = '<RemoveEntry>' }
        $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; Name = 'VerboseStatus'; Type = 'DWord'; Value = 1; Undo = 0 }
        $list += @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'; Name = 'DisplayParameters'; Type = 'DWord'; Value = 1; Undo = 0 }
    }
    return $list
}

function Test-ShellUX {
    param([Parameter(Mandatory)]$Context)
    $cfg = $Context.Profile.modules.shellUX
    $items = @()

    if ($cfg.classicContextMenu -and -not (Test-Path -LiteralPath "$script:ClassicMenuClsid\InprocServer32")) {
        $items += 'Classic Windows 10 right-click context menu not enabled'
    }
    if ($cfg.disableFolderAutoDiscovery) {
        $ft = Get-RegistryValueSafe -Path 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\Bags\AllFolders\Shell' -Name 'FolderType'
        if (-not $ft.Exists -or $ft.Value -ne 'NotSpecified') {
            $items += 'Explorer FolderType != NotSpecified'
        }
    }
    foreach ($e in (Get-ShellUxEntries -Context $Context)) {
        $cur = Get-RegistryValueSafe -Path $e.Path -Name $e.Name
        if (-not $cur.Exists -or ([string]$cur.Value -ne [string]$e.Value)) {
            $items += "ShellUX $($e.Path)\$($e.Name) != $($e.Value)"
        }
    }
    return (New-FckAuditResult -Module 'ShellUX' -Items $items)
}

function Invoke-ShellUX {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.shellUX
    $applied = 0; $skipped = 0

    if ($cfg.classicContextMenu) {
        foreach ($clsidRoot in @(Resolve-FckRegistryPaths -Path $script:ClassicMenuClsid)) {
            $inproc = "$clsidRoot\InprocServer32"
            if (-not (Test-Path -LiteralPath $inproc)) {
                if ($DryRun) {
                    Write-FckLog -Level 'DRYRUN' -Message "ENABLE Classic Context Menu ($inproc)" -LogFile $Context.LogFile -Silent:$Context.Silent
                } else {
                    New-Item -Path $inproc -Force | Out-Null
                    Set-ItemProperty -LiteralPath $inproc -Name '(Default)' -Value '' -Force
                }
                $applied++
            } else { $skipped++ }
        }
    }

    if ($cfg.disableFolderAutoDiscovery) {
        foreach ($shellPath in @(Resolve-FckRegistryPaths -Path 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell')) {
            $ft = Get-RegistryValueSafe -Path "$shellPath\Bags\AllFolders\Shell" -Name 'FolderType'
            if (-not $ft.Exists -or $ft.Value -ne 'NotSpecified') {
                if ($DryRun) {
                    Write-FckLog -Level 'DRYRUN' -Message 'SET Explorer Bags\AllFolders\Shell\FolderType = NotSpecified' -LogFile $Context.LogFile -Silent:$Context.Silent
                } else {
                    Remove-Item -LiteralPath "$shellPath\Bags" -Recurse -Force -ErrorAction SilentlyContinue
                    Remove-Item -LiteralPath "$shellPath\BagMRU" -Recurse -Force -ErrorAction SilentlyContinue
                    Set-RegistryValueSafe -Path "$shellPath\Bags\AllFolders\Shell" -Name 'FolderType' -Type 'String' -Value 'NotSpecified'
                }
                $applied++
            } else { $skipped++ }
        }
    }

    foreach ($e in (Get-ShellUxEntries -Context $Context)) {
        $cur = Get-RegistryValueSafe -Path $e.Path -Name $e.Name
        if ($cur.Exists -and ([string]$cur.Value -eq [string]$e.Value)) { $skipped++; continue }
        Set-RegistryValueSafe -Path $e.Path -Name $e.Name -Type $e.Type -Value $e.Value -DryRun:$DryRun -IgnoreAccessDenied -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }
    return (New-FckActionResult -Module 'ShellUX' -Applied $applied -Skipped $skipped)
}

function Undo-ShellUX {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $reverted = 0
    if (Test-Path -LiteralPath $script:ClassicMenuClsid) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "DELETE $script:ClassicMenuClsid (restore Win11 context menu)" -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            Remove-Item -LiteralPath $script:ClassicMenuClsid -Recurse -Force -ErrorAction SilentlyContinue
        }
        $reverted++
    }
    foreach ($e in (Get-ShellUxEntries -Context $Context)) {
        if ($e.Undo -eq '<RemoveEntry>') {
            if (Remove-RegistryValueSafe -Path $e.Path -Name $e.Name -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) { $reverted++ }
        } else {
            Set-RegistryValueSafe -Path $e.Path -Name $e.Name -Type $e.Type -Value $e.Undo -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
            $reverted++
        }
    }
    return (New-FckActionResult -Module 'ShellUX' -Applied $reverted)
}
