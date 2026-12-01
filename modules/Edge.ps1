# FCKWIN Module: Edge (WebView2-safe removal, 24H2 ISRPS patch, fixed ACL lock, OpenWebSearch IFEO, Unlock)

Set-StrictMode -Version Latest

$script:EdgeDir      = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge'
$script:EdgeCoreDir  = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeCore'
$script:IsrpsPath    = Join-Path $env:SystemRoot 'System32\IntegratedServicesRegionPolicySet.json'
$script:EdgeGuid     = '{1bca278a-5d11-4acf-ad2f-f9ab6d7f93a6}'
$script:Wv2ClientKey = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
$script:OwsDir       = 'C:\ProgramData\FCKWIN\bin'

function Get-ActiveWebView2Version {
    $v = Get-RegistryValueSafe -Path $script:Wv2ClientKey -Name 'pv'
    if ($v.Exists -and $v.Value) { return [string]$v.Value }
    $u = Get-RegistryValueSafe -Path 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft EdgeWebView' -Name 'DisplayVersion'
    if ($u.Exists -and $u.Value) { return [string]$u.Value }
    return $null
}

function Test-EdgeFolderLocked {
    if (-not (Test-Path -LiteralPath $script:EdgeDir)) { return $false }
    try {
        $acl = Get-Acl -LiteralPath $script:EdgeDir
        foreach ($r in $acl.Access) {
            if ($r.AccessControlType -eq 'Deny' -and $r.IdentityReference.Value -match 'SYSTEM') { return $true }
        }
    } catch {}
    return $false
}

function Set-EdgeFolderLock {
    param([switch]$Unlock, [switch]$DryRun, [string]$LogFile, [switch]$Silent)
    $verb = if ($Unlock) { 'UNLOCK' } else { 'LOCK' }
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "EDGE ACL $verb on $script:EdgeDir" -LogFile $LogFile -Silent:$Silent
        return
    }
    if (-not $Unlock -and -not (Test-Path -LiteralPath $script:EdgeDir)) {
        New-Item -ItemType Directory -Path $script:EdgeDir -Force | Out-Null
    }
    if (-not (Test-Path -LiteralPath $script:EdgeDir)) { return }

    $sidAdmins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $sidSystem = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
    $sidTI     = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    $sidUsers  = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-545')
    $inherit   = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $prop      = [System.Security.AccessControl.PropagationFlags]::None

    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetOwner($sidAdmins)
    if ($Unlock) {
        $acl.SetAccessRuleProtection($false, $false)
        foreach ($sid in @($sidAdmins, $sidSystem, $sidTI)) {
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', $inherit, $prop, 'Allow')))
        }
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sidUsers, 'ReadAndExecute', $inherit, $prop, 'Allow')))
    } else {
        # Fix edge_block.ps1 bugs: lock root itself, keep Admins FullControl, Deny Write/Modify only to SYSTEM & TrustedInstaller
        $acl.SetAccessRuleProtection($true, $false)
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sidAdmins, 'FullControl', $inherit, $prop, 'Allow')))
        foreach ($sid in @($sidSystem, $sidTI)) {
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'Write,Modify,CreateDirectories,CreateFiles', $inherit, $prop, 'Deny')))
        }
    }
    Set-Acl -LiteralPath $script:EdgeDir -AclObject $acl
}

function Set-IsrpsEdgeState {
    param([ValidateSet('enabled', 'disabled')][string]$State, [switch]$DryRun, [string]$LogFile, [switch]$Silent)
    if (-not (Test-Path -LiteralPath $script:IsrpsPath)) { return $false }
    $raw = [System.IO.File]::ReadAllText($script:IsrpsPath, [System.Text.Encoding]::UTF8)
    $json = $raw | ConvertFrom-Json
    $entry = $json.policies | Where-Object { $_.guid -eq $script:EdgeGuid } | Select-Object -First 1
    if (-not $entry -or $entry.defaultState -eq $State) { return $false }
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "PATCH $script:IsrpsPath Edge guid -> $State" -LogFile $LogFile -Silent:$Silent
        return $true
    }
    & takeown.exe /f $script:IsrpsPath /a 2>$null | Out-Null
    & icacls.exe $script:IsrpsPath /grant '*S-1-5-32-544:F' 2>$null | Out-Null
    $entry.defaultState = $State
    Write-Utf8NoBom -Path $script:IsrpsPath -Content ($json | ConvertTo-Json -Depth 9)
    return $true
}

function Install-OpenWebSearch {
    param([switch]$Remove, [switch]$DryRun, [string]$LogFile, [switch]$Silent)
    $cmdPath   = Join-Path $script:OwsDir 'OpenWebSearch.cmd'
    $ifeoEdge  = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\msedge.exe'
    $ifeoStub  = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\ie_to_edge_stub.exe'
    $protoKey  = 'HKLM:\SOFTWARE\Classes\microsoft-edge'
    $protoCmd  = "$protoKey\shell\open\command"

    if ($Remove) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message 'REMOVE OpenWebSearch IFEO & microsoft-edge: protocol handler' -LogFile $LogFile -Silent:$Silent
            return
        }
        Remove-Item -LiteralPath "$ifeoEdge\0" -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath "$ifeoStub\0" -Recurse -Force -ErrorAction SilentlyContinue
        Remove-RegistryValueSafe -Path $ifeoEdge -Name 'UseFilter' | Out-Null
        Remove-RegistryValueSafe -Path $ifeoStub -Name 'UseFilter' | Out-Null
        Remove-RegistryValueSafe -Path $protoKey -Name 'NoOpenWith' | Out-Null
        return
    }
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "INSTALL OpenWebSearch redirector at $cmdPath + IFEO + microsoft-edge: handler" -LogFile $LogFile -Silent:$Silent
        return
    }
    if (-not (Test-Path -LiteralPath $script:OwsDir)) {
        New-Item -ItemType Directory -Path $script:OwsDir -Force | Out-Null
    }
    $owsScript = @'
@echo off
setlocal EnableExtensions
set "URL="
for %%A in (%*) do (
  echo %%~A | findstr /I /R "^microsoft-edge: ^http:// ^https://" >nul && set "URL=%%~A"
)
if not defined URL exit /b 0
set "URL=%URL:microsoft-edge:=%"
set "URL=%URL:?url=%"
if "%URL:~0,2%"=="//" set "URL=https:%URL%"
start "" "%URL%"
exit /b 0
'@
    Write-Utf8NoBom -Path $cmdPath -Content $owsScript
    $dbg = "conhost.exe --headless `"$cmdPath`""
    Set-RegistryValueSafe -Path $ifeoEdge -Name 'UseFilter' -Type 'DWord' -Value 1
    Set-RegistryValueSafe -Path "$ifeoEdge\0" -Name 'FilterFullPath' -Type 'String' -Value (Join-Path $script:EdgeDir 'Application\msedge.exe')
    Set-RegistryValueSafe -Path "$ifeoEdge\0" -Name 'Debugger' -Type 'String' -Value $dbg
    # Direct microsoft-edge: protocol handler so links redirect cleanly even after Edge binaries are removed
    Set-RegistryValueSafe -Path $protoKey -Name 'URL Protocol' -Type 'String' -Value ''
    Set-RegistryValueSafe -Path $protoKey -Name 'NoOpenWith' -Type 'String' -Value ''
    Set-RegistryValueSafe -Path $protoCmd -Name '(Default)' -Type 'String' -Value "$dbg `"%1`""
}

function Test-Edge {
    param([Parameter(Mandatory)]$Context)
    $items = @()
    $items += Test-PolicyEntries -Context $Context -ModuleName 'edge'
    if (Test-Path -LiteralPath (Join-Path $script:EdgeDir 'Application\msedge.exe')) {
        $items += 'Edge Win32 binary present (msedge.exe)'
    }
    if ($Context.Profile.modules.edge.folderLock -and -not (Test-EdgeFolderLocked)) {
        $items += "Edge folder ACL lock missing on $script:EdgeDir"
    }
    $cdp = Get-RegistryValueSafe -Path 'HKLM:\SOFTWARE\Microsoft\EdgeUpdateDev\CdpNames' -Name 'msedge-stable-win-x64'
    if (-not $cdp.Exists -or $cdp.Value -ne 'msedge-stable-win-arm64') {
        $items += 'EdgeUpdateDev CdpNames non-domain bypass missing'
    }
    if ($Context.Profile.modules.edge.patchRegionPolicyJson -and (Test-Path -LiteralPath $script:IsrpsPath)) {
        try {
            $j = ([System.IO.File]::ReadAllText($script:IsrpsPath) | ConvertFrom-Json).policies | Where-Object { $_.guid -eq $script:EdgeGuid } | Select-Object -First 1
            if ($j -and $j.defaultState -ne 'enabled') { $items += 'IntegratedServicesRegionPolicySet.json Edge defaultState != enabled' }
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

    # Non-domain WU bypass (AveYo fox technique)
    $cdpPath = 'HKLM:\SOFTWARE\Microsoft\EdgeUpdateDev\CdpNames'
    foreach ($pair in @(
        @{ N = 'msedge-stable-win-x64';     V = 'msedge-stable-win-arm64' },
        @{ N = 'msedge-stable-win-x64-zdp'; V = 'msedge-stable-win-arm64-zdp' },
        @{ N = 'msedge-stable-win-x86';     V = 'msedge-stable-win-arm64' }
    )) {
        $c = Get-RegistryValueSafe -Path $cdpPath -Name $pair.N
        if (-not $c.Exists -or $c.Value -ne $pair.V) {
            Set-RegistryValueSafe -Path $cdpPath -Name $pair.N -Type 'String' -Value $pair.V -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
            $applied++
        }
    }

    if ($cfg.patchRegionPolicyJson) {
        if (Set-IsrpsEdgeState -State 'enabled' -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) { $applied++ }
    }

    # Uninstall Win32 Edge if present (preserving WebView2 unless removeWebView2 is true)
    $edgeExe = Join-Path $script:EdgeDir 'Application\msedge.exe'
    if (Test-Path -LiteralPath $edgeExe) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message 'UNINSTALL Win32 Microsoft Edge & Edge Stable AppX (preserving WebView2)' -LogFile $Context.LogFile -Silent:$Context.Silent
            $applied++
        } else {
            if (Test-EdgeFolderLocked) { Set-EdgeFolderLock -Unlock }
            Get-Process -Name 'msedge', 'MicrosoftEdge*' -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '*webview*' } | Stop-Process -Force -ErrorAction SilentlyContinue
            foreach ($uPath in @(
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge'
            )) {
                foreach ($flag in @('NoRemove', 'NoModify', 'NoRepair')) { Remove-RegistryValueSafe -Path $uPath -Name $flag | Out-Null }
            }
            $setups = @(Get-ChildItem -Path (Join-Path $script:EdgeDir 'Application') -Filter 'setup.exe' -Recurse -ErrorAction SilentlyContinue)
            foreach ($s in $setups) {
                & $s.FullName --uninstall --msedge --system-level --verbose-logging --force-uninstall 2>$null | Out-Null
            }
            # Clean stale EdgeCore versions without touching active WebView2
            if (-not $cfg.removeWebView2 -and (Test-Path -LiteralPath $script:EdgeCoreDir)) {
                $wv2Ver = Get-ActiveWebView2Version
                if ($wv2Ver) {
                    Get-ChildItem -LiteralPath $script:EdgeCoreDir -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne $wv2Ver } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
            # Remove Edge Stable AppX if present (never leaves EndOfLife keys)
            $edgeAppx = @(Get-AppxPackage -AllUsers -Name 'Microsoft.MicrosoftEdge.Stable' -ErrorAction SilentlyContinue)
            foreach ($ea in $edgeAppx) {
                & dism.exe /online /set-nonremovableapppolicy /packagefamily:$($ea.PackageFamilyName) /nonremovable:0 2>$null | Out-Null
                Remove-AppxPackage -Package $ea.PackageFullName -AllUsers -ErrorAction SilentlyContinue | Out-Null
            }
            $applied++
        }
    }

    # Clean Edge Scheduled Tasks (only when removing WebView2)
    $edgeTasks = @(Get-ScheduledTask -TaskName 'MicrosoftEdgeUpdateTaskMachine*' -ErrorAction SilentlyContinue)
    if ($edgeTasks.Count -gt 0 -and $cfg.removeWebView2) {
        foreach ($t in $edgeTasks) {
            if ($DryRun) {
                Write-FckLog -Level 'DRYRUN' -Message "DISABLE TASK $($t.TaskName)" -LogFile $Context.LogFile -Silent:$Context.Silent
            } else {
                Disable-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -ErrorAction SilentlyContinue | Out-Null
            }
            $applied++
        }
    }

    if ($cfg.folderLock -and -not (Test-EdgeFolderLocked)) {
        Set-EdgeFolderLock -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }
    if ($cfg.openWebSearchRedirect) {
        Install-OpenWebSearch -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }
    return (New-FckActionResult -Module 'Edge' -Applied $applied -Skipped $skipped -Errors $errors)
}

function Unlock-EdgeForUpdate {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    Write-FckLog -Level 'UNDO' -Message 'Unlocking Edge for Windows Feature Update (0x800F0922 recovery)...' -LogFile $Context.LogFile -Silent:$Context.Silent
    Set-EdgeFolderLock -Unlock -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
    Install-OpenWebSearch -Remove -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent
    Undo-PolicyEntries -Context $Context -ModuleName 'edge' -DryRun:$DryRun | Out-Null
    if (-not $DryRun) {
        Remove-Item -LiteralPath 'HKLM:\SOFTWARE\Microsoft\EdgeUpdateDev\CdpNames' -Recurse -Force -ErrorAction SilentlyContinue
        Set-RegistryValueSafe -Path 'HKLM:\SOFTWARE\Microsoft\EdgeUpdateDev' -Name 'CanContinueWithMissingUpdate' -Type 'DWord' -Value 1
        # Always purge lingering EndOfLife AppX keys that block LCU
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
