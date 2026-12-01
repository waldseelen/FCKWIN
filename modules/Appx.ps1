# FCKWIN Module: Appx (Deprovision-first categorized purge, Store protection, UScheduler blockers, Xbox cleanup)

Set-StrictMode -Version Latest

function Test-IsProtectedAppx {
    param(
        [Parameter(Mandatory)][string]$PackageName,
        [Parameter(Mandatory)][string[]]$ProtectedList
    )
    foreach ($prot in $ProtectedList) {
        if ($PackageName -like "*$prot*") { return $true }
    }
    return $false
}

function Get-TargetAppxPatterns {
    param([Parameter(Mandatory)]$Context)
    $cats = $Context.Profile.modules.appx.categories
    $patterns = @()
    foreach ($prop in $cats.PSObject.Properties) {
        if ($prop.Value -and $Context.AppsBlacklist.categories.PSObject.Properties[$prop.Name]) {
            $patterns += @($Context.AppsBlacklist.categories.($prop.Name))
        }
    }
    return $patterns
}

function Get-MatchedAppxPackages {
    param([Parameter(Mandatory)]$Context)
    $patterns = Get-TargetAppxPatterns -Context $Context
    $protected = @($Context.AppsBlacklist.protected)
    $provMatches = @()
    $instMatches = @()

    $allProv = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue
    foreach ($p in $allProv) {
        if (Test-IsProtectedAppx -PackageName $p.DisplayName -ProtectedList $protected) { continue }
        foreach ($pat in $patterns) {
            if ($p.DisplayName -like "*$pat*") {
                $provMatches += $p
                break
            }
        }
    }

    $allInst = Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue
    foreach ($i in $allInst) {
        if (Test-IsProtectedAppx -PackageName $i.Name -ProtectedList $protected) { continue }
        foreach ($pat in $patterns) {
            if ($i.Name -like "*$pat*") {
                $instMatches += $i
                break
            }
        }
    }
    return [PSCustomObject]@{ Provisioned = $provMatches; Installed = $instMatches }
}

function Get-XboxTasks {
    param([Parameter(Mandatory)]$Context)
    $matched = @()
    foreach ($t in ($Context.ServicesTasks.scheduledTasks | Where-Object { $_.module -eq 'appx' -and $_.category -eq 'xbox' })) {
        $found = Get-ScheduledTask -TaskPath $t.path -TaskName $t.pattern -ErrorAction SilentlyContinue
        if ($found) { $matched += $found }
    }
    return $matched
}

function Test-Appx {
    param([Parameter(Mandatory)]$Context)
    $items = @()
    $items += Test-PolicyEntries -Context $Context -ModuleName 'appx'
    $m = Get-MatchedAppxPackages -Context $Context
    foreach ($p in $m.Provisioned) { $items += "Provisioned Appx present: $($p.DisplayName)" }
    foreach ($i in $m.Installed)   { $items += "Installed Appx present: $($i.Name)" }

    if ($Context.Profile.modules.appx.categories.xbox) {
        foreach ($s in ($Context.ServicesTasks.services | Where-Object { $_.module -eq 'appx' -and $_.category -eq 'xbox' })) {
            $cur = Get-ServiceStartModeSafe -Name $s.name
            if ($cur -and $cur -ne $s.targetStartType) {
                $items += "Xbox Service $($s.name) is $cur (target: $($s.targetStartType))"
            }
        }
        foreach ($tk in (Get-XboxTasks -Context $Context | Where-Object { $_.State -ne 'Disabled' })) {
            $items += "Xbox Task enabled: $($tk.TaskPath)$($tk.TaskName)"
        }
    }
    $wf = try { Get-WindowsOptionalFeature -Online -FeatureName 'WorkFolders-Client' -ErrorAction SilentlyContinue } catch { $null }
    if ($wf -and $wf.State -eq 'Enabled') { $items += 'Optional Feature [WorkFolders-Client] is Enabled' }
    $sr = try { Get-WindowsCapability -Online -Name 'App.StepsRecorder*' -ErrorAction SilentlyContinue | Where-Object { $_.State -eq 'Installed' } } catch { @() }
    foreach ($c in @($sr)) { $items += "Capability installed: $($c.Name)" }
    return (New-FckAuditResult -Module 'Appx' -Items $items)
}

function Invoke-Appx {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $applied = 0; $skipped = 0; $errors = @()

    $polRes = Invoke-PolicyEntries -Context $Context -ModuleName 'appx' -DryRun:$DryRun
    $applied += $polRes.Applied; $skipped += $polRes.Skipped

    $m = Get-MatchedAppxPackages -Context $Context

    # Invariant: Always deprovision BEFORE Remove-AppxPackage -AllUsers (avoids 0x80070002)
    foreach ($p in $m.Provisioned) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "DEPROVISION Appx: $($p.PackageName)" -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            try {
                Write-FckLog -Level 'APPLY' -Message "DEPROVISION Appx: $($p.DisplayName)" -LogFile $Context.LogFile -Silent:$Context.Silent
                Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -ErrorAction Stop | Out-Null
            } catch {
                $errors += "Deprovision failed ($($p.DisplayName)): $($_.Exception.Message)"
            }
        }
        $applied++
    }

    foreach ($i in $m.Installed) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "REMOVE Appx (-AllUsers): $($i.PackageFullName)" -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            try {
                Write-FckLog -Level 'APPLY' -Message "REMOVE Appx (-AllUsers): $($i.Name)" -LogFile $Context.LogFile -Silent:$Context.Silent
                Remove-AppxPackage -Package $i.PackageFullName -AllUsers -ErrorAction Stop | Out-Null
            } catch {
                $errors += "Remove-AppxPackage failed ($($i.Name)): $($_.Exception.Message)"
            }
        }
        $applied++
    }

    # Block OOBE Outlook & DevHome re-provisioning (tiny11 / Atlas / ReviOS pattern)
    foreach ($oobeKey in @('DevHomeUpdate', 'OutlookUpdate')) {
        $uPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Orchestrator\UScheduler\$oobeKey"
        $oPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Orchestrator\UScheduler_Oobe\$oobeKey"
        Set-RegistryValueSafe -Path $uPath -Name 'workCompleted' -Type 'DWord' -Value 1 -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        if (-not $DryRun -and (Test-Path -LiteralPath $oPath)) {
            Remove-Item -LiteralPath $oPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # Xbox services, tasks & ms-gamebar popup suppression (safe for EAC/BattlEye/Vanguard)
    if ($Context.Profile.modules.appx.categories.xbox) {
        foreach ($s in ($Context.ServicesTasks.services | Where-Object { $_.module -eq 'appx' -and $_.category -eq 'xbox' })) {
            if (Set-ServiceStartModeSafe -Name $s.name -StartType $s.targetStartType -StopIfDisabling -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
                $applied++
            }
        }
        foreach ($tk in (Get-XboxTasks -Context $Context | Where-Object { $_.State -ne 'Disabled' })) {
            if ($DryRun) { Write-FckLog -Level 'DRYRUN' -Message "DISABLE TASK $($tk.TaskPath)$($tk.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent }
            else {
                Disable-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction SilentlyContinue | Out-Null
                Write-FckLog -Level 'APPLY' -Message "DISABLE TASK $($tk.TaskPath)$($tk.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
            }
            $applied++
        }
        Set-RegistryValueSafe -Path 'HKCU:\System\GameConfigStore' -Name 'GameDVR_Enabled' -Type 'DWord' -Value 0 -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        Set-RegistryValueSafe -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' -Name 'AllowGameDVR' -Type 'DWord' -Value 0 -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        # Suppress 'You'll need a new app to open this ms-gamebar link' dialog
        Set-RegistryValueSafe -Path 'HKCU:\SOFTWARE\Classes\ms-gamebar' -Name 'NoOpenWith' -Type 'String' -Value '' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        Set-RegistryValueSafe -Path 'HKCU:\SOFTWARE\Classes\ms-gamebar\shell\open\command' -Name '(Default)' -Type 'String' -Value 'cmd.exe /c exit 0' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
    }

    # Disable legacy WorkFolders-Client & Steps Recorder bloat
    $wf = try { Get-WindowsOptionalFeature -Online -FeatureName 'WorkFolders-Client' -ErrorAction SilentlyContinue } catch { $null }
    if ($wf -and $wf.State -eq 'Enabled') {
        if ($DryRun) { Write-FckLog -Level 'DRYRUN' -Message 'DISABLE Optional Feature: WorkFolders-Client' -LogFile $Context.LogFile -Silent:$Context.Silent }
        else {
            Write-FckLog -Level 'APPLY' -Message 'DISABLE Optional Feature: WorkFolders-Client' -LogFile $Context.LogFile -Silent:$Context.Silent
            try { Disable-WindowsOptionalFeature -Online -FeatureName 'WorkFolders-Client' -NoRestart -ErrorAction SilentlyContinue | Out-Null } catch {}
        }
        $applied++
    }
    $sr = try { Get-WindowsCapability -Online -Name 'App.StepsRecorder*' -ErrorAction SilentlyContinue | Where-Object { $_.State -eq 'Installed' } } catch { @() }
    foreach ($c in @($sr)) {
        if ($DryRun) { Write-FckLog -Level 'DRYRUN' -Message "REMOVE Capability: $($c.Name)" -LogFile $Context.LogFile -Silent:$Context.Silent }
        else {
            Write-FckLog -Level 'APPLY' -Message "REMOVE Capability: $($c.Name)" -LogFile $Context.LogFile -Silent:$Context.Silent
            try { Remove-WindowsCapability -Online -Name $c.Name -ErrorAction SilentlyContinue | Out-Null } catch {}
        }
        $applied++
    }

    return (New-FckActionResult -Module 'Appx' -Applied $applied -Skipped $skipped -Errors $errors)
}

function Undo-Appx {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $reverted = Undo-PolicyEntries -Context $Context -ModuleName 'appx' -DryRun:$DryRun
    $baseline = Get-FckBaselineState -Context $Context
    foreach ($s in ($Context.ServicesTasks.services | Where-Object { $_.module -eq 'appx' -and $_.category -eq 'xbox' })) {
        $orig = $s.originalStartType
        if ($baseline -and $baseline.services.PSObject.Properties[$s.name]) {
            $orig = [string]$baseline.services.($s.name)
        }
        if (Set-ServiceStartModeSafe -Name $s.name -StartType $orig -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
            $reverted++
        }
    }
    foreach ($tk in (Get-XboxTasks -Context $Context)) {
        if (-not $DryRun) { Enable-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction SilentlyContinue | Out-Null }
        $reverted++
    }
    Remove-RegistryValueSafe -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' -Name 'AllowGameDVR' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent | Out-Null
    if (-not $DryRun) {
        Remove-Item -LiteralPath 'HKCU:\SOFTWARE\Classes\ms-gamebar' -Recurse -Force -ErrorAction SilentlyContinue
    }
    return (New-FckActionResult -Module 'Appx' -Applied $reverted)
}
