# FCKWIN Module: Edge (WebView2-safe removal, EdgeUpdate kill, EdgeCore prune, 24H2 ISRPS, ACL lock, OpenWebSearch, Unlock)

Set-StrictMode -Version Latest

function Test-Edge {
    param([Parameter(Mandatory)]$Context)
    $items = @()
    $items += Test-PolicyEntries -Context $Context -ModuleName 'edge'

    foreach ($root in (Get-EdgeRoots)) {
        if (Test-Path -LiteralPath (Join-Path $root 'Application\msedge.exe')) {
            $items += "Edge binary present: $root\Application\msedge.exe"
        }
    }
    if ((Test-Path -LiteralPath (Join-Path $script:EdgeUpdateDir 'MicrosoftEdgeUpdate.exe')) -or
        (Test-Path -LiteralPath (Join-Path $script:EdgeUpdateDir 'CopilotUpdate.exe'))) {
        $items += "EdgeUpdate/CopilotUpdate binary present: $script:EdgeUpdateDir"
    }
    if ($Context.Profile.modules.edge.removeWebView2 -and (Test-Path -LiteralPath (Join-Path $script:EdgeWebViewDir 'Application'))) {
        $items += "EdgeWebView2 runtime present: $script:EdgeWebViewDir"
    }
    foreach ($svc in $script:EdgeServices) {
        $mode = Get-ServiceStartModeSafe -Name $svc
        if ($mode -and $mode -ne 'Disabled') { $items += "Edge service [$svc] is $mode (target: Disabled)" }
    }
    foreach ($t in @(Get-ScheduledTask -TaskName 'MicrosoftEdgeUpdate*' -ErrorAction SilentlyContinue)) {
        $items += "EdgeUpdate task present: $($t.TaskName) ($($t.State))"
    }
    if (Test-Path -LiteralPath $script:EdgeCoreDir) {
        $wv2Ver = Get-ActiveWebView2Version
        $coreDirs = @(Get-ChildItem -LiteralPath $script:EdgeCoreDir -Directory -ErrorAction SilentlyContinue)
        $stale = @(if ($wv2Ver) { $coreDirs | Where-Object { $_.Name -ne $wv2Ver } } else { $coreDirs })
        if ($stale.Count -gt 0 -and ($Context.Profile.modules.edge.removeWebView2 -or $wv2Ver)) {
            $items += "EdgeCore contains $($stale.Count) non-WebView2/removable folder(s)"
        }
    }
    if ($Context.Profile.modules.edge.folderLock) {
        $lockTargets = @($script:EdgeDir, $script:EdgeUpdateDir)
        if ($Context.Profile.modules.edge.removeWebView2) { $lockTargets += @($script:EdgeWebViewDir, $script:EdgeCoreDir) }
        foreach ($lockDir in $lockTargets) {
            if (-not (Test-FolderAclLocked -Path $lockDir)) { $items += "Edge folder ACL lock missing on $lockDir" }
        }
    }
    foreach ($e in @(Get-EdgeNonDomainRegEntries -RemoveWebView2 ([bool]$Context.Profile.modules.edge.removeWebView2))) {
        $cur = Get-RegistryValueSafe -Path $e.Path -Name $e.Name
        if (-not $cur.Exists -or ([string]$cur.Value -ne [string]$e.Value)) {
            $items += "Edge block missing: $($e.Path)\$($e.Name)"
        }
    }
    if ($Context.Profile.modules.edge.patchRegionPolicyJson -and (Test-Path -LiteralPath $script:IsrpsPath)) {
        try {
            $j = ([System.IO.File]::ReadAllText($script:IsrpsPath) | ConvertFrom-Json).policies | Where-Object { $_.guid -eq $script:EdgeIsrpsGuid } | Select-Object -First 1
            if ($j -and $j.PSObject.Properties['defaultState'] -and $j.defaultState -ne 'enabled') { $items += 'IntegratedServicesRegionPolicySet.json Edge defaultState != enabled' }
        } catch {}
    }
    return (New-FckAuditResult -Module 'Edge' -Items $items)
}

function Invoke-Edge {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.edge
    $applied = 0; $skipped = 0; $errors = @()

    $polRes = Invoke-PolicyEntries -Context $Context -ModuleName 'edge' -DryRun:$DryRun
    $applied += $polRes.Applied; $skipped += $polRes.Skipped

    foreach ($e in @(Get-EdgeNonDomainRegEntries -RemoveWebView2 ([bool]$cfg.removeWebView2))) {
        $cur = Get-RegistryValueSafe -Path $e.Path -Name $e.Name
        if ($cur.Exists -and ([string]$cur.Value -eq [string]$e.Value)) { $skipped++; continue }
        Set-RegistryValueSafe -Path $e.Path -Name $e.Name -Type $e.Type -Value $e.Value -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }
    if ($cfg.patchRegionPolicyJson) {
        if (Set-IsrpsEdgeState -State 'enabled' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) { $applied++ }
    }

    # Always stop & disable EdgeUpdate services and unregister EdgeUpdate tasks so Edge cannot silently reinstall
    foreach ($svc in $script:EdgeServices) {
        if (Set-ServiceStartModeSafe -Name $svc -StartType 'Disabled' -StopIfDisabling -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
            $applied++
        }
    }
    foreach ($t in @(Get-ScheduledTask -TaskName 'MicrosoftEdgeUpdate*' -ErrorAction SilentlyContinue)) {
        if ($DryRun) { Write-FckLog -Level 'DRYRUN' -Message "UNREGISTER TASK $($t.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent }
        else {
            Disable-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -ErrorAction SilentlyContinue | Out-Null
            Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
            Write-FckLog -Level 'APPLY' -Message "UNREGISTER TASK $($t.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
        }
        $applied++
    }

    $hasEdgeFiles = $false
    foreach ($r in (Get-EdgeRoots)) {
        if ((Test-Path -LiteralPath (Join-Path $r 'Application\msedge.exe')) -or (Get-ChildItem -LiteralPath $r -Force -ErrorAction SilentlyContinue | Select-Object -First 1)) {
            $hasEdgeFiles = $true; break
        }
    }
    $hasEdgeUpdate = (Test-Path -LiteralPath $script:EdgeUpdateDir) -and (@(Get-ChildItem -LiteralPath $script:EdgeUpdateDir -Force -ErrorAction SilentlyContinue).Count -gt 0)
    $hasWv2Files   = [bool]$cfg.removeWebView2 -and (Test-Path -LiteralPath $script:EdgeWebViewDir) -and (@(Get-ChildItem -LiteralPath $script:EdgeWebViewDir -Force -ErrorAction SilentlyContinue).Count -gt 0)
    $wv2VerPre = Get-ActiveWebView2Version
    $hasStaleCore = $false
    if (Test-Path -LiteralPath $script:EdgeCoreDir) {
        if ($cfg.removeWebView2) { $hasStaleCore = (@(Get-ChildItem -LiteralPath $script:EdgeCoreDir -Force -ErrorAction SilentlyContinue).Count -gt 0) }
        elseif ($wv2VerPre) {
            $hasStaleCore = @(Get-ChildItem -LiteralPath $script:EdgeCoreDir -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne $wv2VerPre }).Count -gt 0
        }
    }

    if ($hasEdgeFiles -or $hasEdgeUpdate -or $hasWv2Files -or $hasStaleCore) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message 'UNINSTALL & PURGE Microsoft Edge, EdgeUpdate, CopilotUpdate, and EdgeCore/WebView2' -LogFile $Context.LogFile -Silent:$Context.Silent
            $applied++
        } else {
            foreach ($lockDir in @($script:EdgeDir, $script:EdgeUpdateDir, $script:EdgeWebViewDir, $script:EdgeCoreDir)) {
                if (Test-FolderAclLocked -Path $lockDir) { Set-FolderAclLock -Path $lockDir -Unlock }
            }
            foreach ($devPath in @('HKLM:\SOFTWARE\Microsoft\EdgeUpdateDev', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdateDev')) {
                Set-RegistryValueSafe -Path $devPath -Name 'AllowUninstall' -Type 'DWord' -Value 1
            }
            foreach ($uPath in @(
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge',
                'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge'
            )) {
                if (Test-Path -LiteralPath $uPath) {
                    foreach ($flag in @('NoRemove', 'NoModify', 'NoRepair')) { Remove-RegistryValueSafe -Path $uPath -Name $flag | Out-Null }
                    Set-RegistryValueSafe -Path $uPath -Name 'ForceRemove' -Type 'DWord' -Value 1
                    Set-RegistryValueSafe -Path $uPath -Name 'Delete' -Type 'DWord' -Value 1
                }
            }
            $edgeVers = @()
            foreach ($r in (Get-EdgeRoots)) {
                $appDir = Join-Path $r 'Application'
                if (Test-Path -LiteralPath $appDir) {
                    $edgeVers += @(Get-ChildItem -LiteralPath $appDir -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d+\.\d+' } | Select-Object -ExpandProperty Name)
                }
            }
            $procNames = @('msedge', 'MicrosoftEdge*', 'chredge', 'CopilotUpdate', 'msedgeupdate', 'Widgets', 'WidgetService')
            if ($cfg.removeWebView2) { $procNames += 'msedgewebview2' }
            Get-Process -Name $procNames -ErrorAction SilentlyContinue |
                Where-Object { $cfg.removeWebView2 -or $_.Name -notlike '*webview*' } |
                Stop-Process -Force -ErrorAction SilentlyContinue

            Write-FckLog -Level 'APPLY' -Message 'Running Edge uninstallers and purging Edge/EdgeUpdate/CopilotUpdate binaries...' -LogFile $Context.LogFile -Silent:$Context.Silent
            foreach ($r in (Get-EdgeRoots)) {
                foreach ($s in @(Get-ChildItem -LiteralPath $r -Filter 'setup.exe' -Recurse -ErrorAction SilentlyContinue)) {
                    $lvlArg = if ($r -like "$env:LOCALAPPDATA*") { '--user-level' } else { '--system-level' }
                    try { Start-Process -FilePath $s.FullName -ArgumentList "--uninstall --msedge $lvlArg --verbose-logging --force-uninstall" -Wait -WindowStyle Hidden -ErrorAction SilentlyContinue } catch {}
                }
            }
            if ($cfg.removeWebView2) {
                foreach ($s in @(Get-ChildItem -LiteralPath $script:EdgeWebViewDir -Filter 'setup.exe' -Recurse -ErrorAction SilentlyContinue)) {
                    try { Start-Process -FilePath $s.FullName -ArgumentList '--uninstall --msedgewebview --system-level --verbose-logging --force-uninstall' -Wait -WindowStyle Hidden -ErrorAction SilentlyContinue } catch {}
                }
                if (-not (Remove-DirectoryForce -Path $script:EdgeWebViewDir)) { $errors += "Could not fully delete $script:EdgeWebViewDir (locked by running process)" }
            }
            foreach ($ea in @(Get-AppxPackage -AllUsers -Name 'Microsoft.MicrosoftEdge*' -ErrorAction SilentlyContinue)) {
                if ($ea.Name -eq 'Microsoft.MicrosoftEdgeDevToolsClient') { continue }
                try {
                    Invoke-NativeSafe -FilePath 'dism.exe' -ArgumentList @('/online', '/set-nonremovableapppolicy', "/packagefamily:$($ea.PackageFamilyName)", '/nonremovable:0') | Out-Null
                    Remove-AppxPackage -Package $ea.PackageFullName -AllUsers -ErrorAction Stop | Out-Null
                } catch {}
            }
            foreach ($r in (Get-EdgeRoots)) {
                if (-not (Remove-DirectoryForce -Path $r)) { $errors += "Could not fully delete $r" }
            }
            foreach ($upd in @($script:EdgeUpdateDir, (Join-Path $env:ProgramData 'Microsoft\EdgeUpdate'), (Join-Path $env:LOCALAPPDATA 'Microsoft\EdgeUpdate'), (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Temp'))) {
                if (-not (Remove-DirectoryForce -Path $upd)) { $errors += "Could not fully delete $upd" }
            }
            if (Test-Path -LiteralPath $script:EdgeCoreDir) {
                if ($cfg.removeWebView2) {
                    if (-not (Remove-DirectoryForce -Path $script:EdgeCoreDir)) { $errors += "Could not fully delete $script:EdgeCoreDir" }
                } else {
                    $wv2Ver = Get-ActiveWebView2Version
                    foreach ($d in @(Get-ChildItem -LiteralPath $script:EdgeCoreDir -Directory -ErrorAction SilentlyContinue)) {
                        if (($wv2Ver -and $d.Name -ne $wv2Ver) -or (-not $wv2Ver -and ($edgeVers -contains $d.Name))) {
                            if (-not (Remove-DirectoryForce -Path $d.FullName)) { $errors += "Could not fully delete $($d.FullName)" }
                        }
                    }
                }
            }
            foreach ($rk in @(
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge',
                'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge',
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe',
                "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\$script:EdgeClientUid",
                "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\$script:CopilotUpdGuid",
                "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$script:CopilotUpdGuid",
                'HKLM:\SOFTWARE\Classes\AppID\MicrosoftEdgeUpdate.exe',
                'HKLM:\SOFTWARE\Classes\AppID\{1FCBE96C-1697-43AF-9140-2897C7C69767}'
            )) { Remove-Item -LiteralPath $rk -Recurse -Force -ErrorAction SilentlyContinue }
            Remove-RegistryValueSafe -Path 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate' -Name 'CopilotUpdatePath' | Out-Null
            Remove-RegistryValueSafe -Path 'HKLM:\SOFTWARE\Microsoft\EdgeUpdate' -Name 'CopilotUpdatePath' | Out-Null
            if ($cfg.removeWebView2) {
                foreach ($wk in @(
                    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft EdgeWebView',
                    "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\$script:Wv2Guid",
                    "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$script:Wv2Guid"
                )) { Remove-Item -LiteralPath $wk -Recurse -Force -ErrorAction SilentlyContinue }
            }
            foreach ($lnk in @(
                (Join-Path $env:PUBLIC 'Desktop\Microsoft Edge.lnk'),
                (Join-Path $env:USERPROFILE 'Desktop\Microsoft Edge.lnk'),
                (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Microsoft Edge.lnk')
            )) { Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue }
            $applied++
        }
    }

    if ($cfg.folderLock) {
        $lockDirs = @($script:EdgeDir, $script:EdgeUpdateDir)
        if ($cfg.removeWebView2) { $lockDirs += @($script:EdgeWebViewDir, $script:EdgeCoreDir) }
        foreach ($lockDir in $lockDirs) {
            if (-not (Test-FolderAclLocked -Path $lockDir)) {
                Set-FolderAclLock -Path $lockDir -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
                $applied++
            }
        }
    }
    if ($cfg.openWebSearchRedirect) {
        $owsCmd = Join-Path $script:OwsDir 'OpenWebSearch.cmd'
        $ifeoCur = Get-RegistryValueSafe -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\msedge.exe\0' -Name 'Debugger'
        if ((Test-Path -LiteralPath $owsCmd) -and $ifeoCur.Exists -and ([string]$ifeoCur.Value -like "*$owsCmd*")) {
            $skipped++
        } else {
            Install-OpenWebSearch -OsBuild $Context.OsInfo.BuildNumber -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
            $applied++
        }
    }
    return (New-FckActionResult -Module 'Edge' -Applied $applied -Skipped $skipped -Errors $errors)
}

function Unlock-EdgeForUpdate {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    Write-FckLog -Level 'UNDO' -Message 'Unlocking Edge for Windows Feature Update (0x800F0922 recovery)...' -LogFile $Context.LogFile -Silent:$Context.Silent
    foreach ($lockDir in @($script:EdgeDir, $script:EdgeUpdateDir, $script:EdgeWebViewDir, $script:EdgeCoreDir)) {
        Set-FolderAclLock -Path $lockDir -Unlock -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
    }
    Install-OpenWebSearch -Remove -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
    Undo-PolicyEntries -Context $Context -ModuleName 'edge' -DryRun:$DryRun | Out-Null
    foreach ($e in @(Get-EdgeNonDomainRegEntries -RemoveWebView2 $true)) {
        Remove-RegistryValueSafe -Path $e.Path -Name $e.Name -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent | Out-Null
    }
    foreach ($svc in $script:EdgeServices) {
        Set-ServiceStartModeSafe -Name $svc -StartType 'Manual' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent | Out-Null
    }
    if (-not $DryRun) {
        foreach ($t in @(Get-ScheduledTask -TaskName 'MicrosoftEdgeUpdate*' -ErrorAction SilentlyContinue)) {
            Enable-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -ErrorAction SilentlyContinue | Out-Null
        }
        Set-RegistryValueSafe -Path 'HKLM:\SOFTWARE\Microsoft\EdgeUpdateDev' -Name 'CanContinueWithMissingUpdate' -Type 'DWord' -Value 1
        $eolRoot = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\EndOfLife'
        if (Test-Path -LiteralPath $eolRoot) {
            Get-ChildItem -LiteralPath $eolRoot -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like '*Edge*' } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Undo-Edge {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    Unlock-EdgeForUpdate -Context $Context -DryRun:$DryRun
    return (New-FckActionResult -Module 'Edge' -Applied 1)
}
