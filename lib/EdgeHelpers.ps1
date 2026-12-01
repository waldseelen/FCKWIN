# FCKWIN Core Library: Edge Uninstall, ACL Locks, Non-Domain Blocks, ISRPS Patch & OpenWebSearch

Set-StrictMode -Version Latest

$script:EdgeDir       = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge'
$script:EdgeCoreDir   = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeCore'
$script:EdgeUpdateDir = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeUpdate'
$script:IsrpsPath     = Join-Path $env:SystemRoot 'System32\IntegratedServicesRegionPolicySet.json'
$script:EdgeIsrpsGuid = '{1bca278a-5d11-4acf-ad2f-f9ab6d7f93a6}'
$script:EdgeClientUid = '{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}'
$script:Wv2Guid       = '{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
$script:OwsDir        = 'C:\ProgramData\FCKWIN\bin'
$script:EdgeServices  = @('edgeupdate', 'edgeupdatem', 'MicrosoftEdgeElevationService')

function Get-EdgeRoots {
    return @($script:EdgeDir, (Join-Path $env:ProgramFiles 'Microsoft\Edge'), (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge'))
}

function Get-ActiveWebView2Version {
    foreach ($p in @(
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\$script:Wv2Guid",
        "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$script:Wv2Guid"
    )) {
        $v = Get-RegistryValueSafe -Path $p -Name 'pv'
        if ($v.Exists -and $v.Value) { return [string]$v.Value }
    }
    foreach ($u in @(
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft EdgeWebView',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft EdgeWebView'
    )) {
        $v = Get-RegistryValueSafe -Path $u -Name 'DisplayVersion'
        if ($v.Exists -and $v.Value) { return [string]$v.Value }
    }
    return $null
}

function Remove-DirectoryForce {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $Path) {
        Invoke-NativeSafe -FilePath 'takeown.exe' -ArgumentList @('/f', $Path, '/r', '/d', 'y') | Out-Null
        Invoke-NativeSafe -FilePath 'icacls.exe' -ArgumentList @($Path, '/reset', '/t', '/c', '/q') | Out-Null
        Invoke-NativeSafe -FilePath 'icacls.exe' -ArgumentList @($Path, '/grant', '*S-1-5-32-544:F', '/t', '/c', '/q') | Out-Null
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-FolderAclLocked {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    try {
        $acl = Get-Acl -LiteralPath $Path
        foreach ($r in $acl.Access) {
            if ($r.AccessControlType -eq 'Deny' -and $r.IdentityReference.Value -match 'SYSTEM') { return $true }
        }
    } catch {}
    return $false
}

function Set-FolderAclLock {
    param([Parameter(Mandatory)][string]$Path, [switch]$Unlock, [switch]$DryRun, [string]$LogFile, [switch]$Silent)
    $verb = if ($Unlock) { 'UNLOCK' } else { 'LOCK' }
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "EDGE ACL $verb on $Path" -LogFile $LogFile -Silent:$Silent
        return
    }
    if (-not $Unlock -and -not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
    if (-not (Test-Path -LiteralPath $Path)) { return }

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
        $acl.SetAccessRuleProtection($true, $false)
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sidAdmins, 'FullControl', $inherit, $prop, 'Allow')))
        foreach ($sid in @($sidSystem, $sidTI)) {
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'Write,Modify,CreateDirectories,CreateFiles', $inherit, $prop, 'Deny')))
        }
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
    Write-FckLog -Level 'APPLY' -Message "EDGE ACL $verb on $Path" -LogFile $LogFile -Silent:$Silent
}

function Set-IsrpsEdgeState {
    param([ValidateSet('enabled', 'disabled')][string]$State, [switch]$DryRun, [string]$LogFile, [switch]$Silent)
    if (-not (Test-Path -LiteralPath $script:IsrpsPath)) { return $false }
    $raw = [System.IO.File]::ReadAllText($script:IsrpsPath, [System.Text.Encoding]::UTF8)
    $json = $raw | ConvertFrom-Json
    $entry = $json.policies | Where-Object { $_.guid -eq $script:EdgeIsrpsGuid } | Select-Object -First 1
    if (-not $entry -or $entry.defaultState -eq $State) { return $false }
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "PATCH $script:IsrpsPath Edge guid -> $State" -LogFile $LogFile -Silent:$Silent
        return $true
    }
    Invoke-NativeSafe -FilePath 'takeown.exe' -ArgumentList @('/f', $script:IsrpsPath, '/a') | Out-Null
    Invoke-NativeSafe -FilePath 'icacls.exe' -ArgumentList @($script:IsrpsPath, '/grant', '*S-1-5-32-544:F') | Out-Null
    $entry.defaultState = $State
    Write-Utf8NoBom -Path $script:IsrpsPath -Content ($json | ConvertTo-Json -Depth 9)
    Write-FckLog -Level 'APPLY' -Message "PATCH $script:IsrpsPath Edge guid -> $State" -LogFile $LogFile -Silent:$Silent
    return $true
}

function Get-EdgeNonDomainRegEntries {
    $uid = $script:EdgeClientUid
    $list = @()
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft')) {
        $list += @{ Path = "$root\EdgeUpdate"; Name = 'DoNotUpdateToEdgeWithChromium'; Type = 'DWord'; Value = 1 }
        $list += @{ Path = "$root\EdgeUpdate"; Name = 'UpdaterExperimentationAndConfigurationServiceControl'; Type = 'DWord'; Value = 0 }
        $list += @{ Path = "$root\EdgeUpdate"; Name = 'InstallDefault'; Type = 'DWord'; Value = 0 }
        $list += @{ Path = "$root\EdgeUpdate"; Name = "Install$uid"; Type = 'DWord'; Value = 0 }
        $list += @{ Path = "$root\EdgeUpdate"; Name = "EdgePreview$uid"; Type = 'DWord'; Value = 0 }
        $list += @{ Path = "$root\EdgeUpdate"; Name = "Update$uid"; Type = 'DWord'; Value = 2 }
        $list += @{ Path = "$root\EdgeUpdateDev\CdpNames"; Name = 'msedge-stable-win-x64';     Type = 'String'; Value = 'msedge-stable-win-arm64' }
        $list += @{ Path = "$root\EdgeUpdateDev\CdpNames"; Name = 'msedge-stable-win-x64-zdp'; Type = 'String'; Value = 'msedge-stable-win-arm64-zdp' }
        $list += @{ Path = "$root\EdgeUpdateDev\CdpNames"; Name = 'msedge-stable-win-x86';     Type = 'String'; Value = 'msedge-stable-win-arm64' }
        $list += @{ Path = "$root\MicrosoftEdge\Main";         Name = 'AllowPrelaunch';     Type = 'DWord'; Value = 0 }
        $list += @{ Path = "$root\MicrosoftEdge\TabPreloader"; Name = 'AllowTabPreloading'; Type = 'DWord'; Value = 0 }
        foreach ($trg in @('on-os-upgrade', 'on-logon', 'on-logon-autolaunch', 'on-logon-startup-boost')) {
            $cmdKey = "$root\EdgeUpdate\Clients\$uid\Commands\$trg"
            $list += @{ Path = $cmdKey; Name = 'AutoRunOnLogon';     Type = 'DWord'; Value = 0 }
            $list += @{ Path = $cmdKey; Name = 'AutoRunOnOSUpgrade'; Type = 'DWord'; Value = 0 }
            $list += @{ Path = $cmdKey; Name = 'Enabled';            Type = 'DWord'; Value = 0 }
        }
    }
    $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{9459C573-B17A-45AE-9F64-1857B5D58CEE}'; Name = 'IsInstalled'; Type = 'DWord'; Value = 0 }
    $list += @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\MicrosoftEdgeUpdate.exe'; Name = 'Debugger'; Type = 'String'; Value = 'rundll32.exe' }
    return $list
}

function Install-OpenWebSearch {
    param([int]$OsBuild = 26200, [switch]$Remove, [switch]$DryRun, [string]$LogFile, [switch]$Silent)
    $cmdPath  = Join-Path $script:OwsDir 'OpenWebSearch.cmd'
    $ifeoEdge = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\msedge.exe'
    $protoKey = 'HKLM:\SOFTWARE\Classes\microsoft-edge'
    $htmKey   = 'HKLM:\SOFTWARE\Classes\MSEdgeHTM'

    if ($Remove) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message 'REMOVE OpenWebSearch IFEO, microsoft-edge: & MSEdgeHTM handlers' -LogFile $LogFile -Silent:$Silent
            return
        }
        Remove-Item -LiteralPath "$ifeoEdge\0" -Recurse -Force -ErrorAction SilentlyContinue
        Remove-RegistryValueSafe -Path $ifeoEdge -Name 'UseFilter' | Out-Null
        Remove-RegistryValueSafe -Path $protoKey -Name 'NoOpenWith' | Out-Null
        Remove-RegistryValueSafe -Path $htmKey   -Name 'NoOpenWith' | Out-Null
        return
    }
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "INSTALL OpenWebSearch redirector ($cmdPath) + IFEO + microsoft-edge:/MSEdgeHTM" -LogFile $LogFile -Silent:$Silent
        return
    }
    if (-not (Test-Path -LiteralPath $script:OwsDir)) { New-Item -ItemType Directory -Path $script:OwsDir -Force | Out-Null }
    $owsScript = @'
@echo off
setlocal EnableExtensions
set "ProgID="
for /f "skip=2 tokens=2*" %%A in ('reg query "HKCU\SOFTWARE\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice" /v ProgID 2^>nul') do set "ProgID=%%B"
if not defined ProgID exit /b 0
if /I "%ProgID%"=="MSEdgeHTM" exit /b 0
set "CMD="
for /f "tokens=1,2,*" %%A in ('reg query "HKCR\%ProgID%\shell\open\command" /ve 2^>nul ^| findstr /I "REG_"') do set "CMD=%%C"
set "BROWSER="
for %%B in (%CMD%) do if not defined BROWSER set "BROWSER=%%~B"
if not defined BROWSER exit /b 0
set "CLI=%CMDCMDLINE:"=``% "
set "CLI=%CLI:*msedge.exe`` =%"
set "CLI=%CLI:*msedge.exe =%"
set "CLI=%CLI:*OpenWebSearch.cmd`` =%"
set "CLI=%CLI:*OpenWebSearch.cmd =%"
set "URL=%CLI:*microsoft-edge=%"
if "%URL%"=="%CLI%" exit /b 0
set "URL=http%URL:*http=%"
if "%URL:~-2%"=="``" set "URL=%URL:~0,-2%"
if "%URL:~-1%"==" " set "URL=%URL:~0,-1%"
call :dec_url
start "" "%BROWSER%" "%URL%"
exit /b 0

:dec_url
set ".=%URL:!=}%" & setlocal enabledelayedexpansion
set ".=!.:%%={!" & set ".=!.:{3A=:!" & set ".=!.:{2F=/!" & set ".=!.:{3F=?!" & set ".=!.:{23=#!"
set ".=!.:{40=@!" & set ".=!.:{21=}!" & set ".=!.:{24=$!" & set ".=!.:{26=&!" & set ".=!.:{3D==!"
set ".=!.:{2B=+!" & set ".=!.:{2C=,!" & set ".=!.:{3B=;!" & set ".=!.:{25=%%!" & set ".=!.:{20= !"
endlocal & set "URL=%.:}=!%" & exit /b 0
'@
    Write-Utf8NoBom -Path $cmdPath -Content $owsScript
    $minArg = if ($OsBuild -gt 25179) { '--width 1 --height 1' } else { '--headless' }
    $dbg = "conhost.exe $minArg `"$cmdPath`""
    Set-RegistryValueSafe -Path $ifeoEdge -Name 'UseFilter' -Type 'DWord' -Value 1
    Set-RegistryValueSafe -Path "$ifeoEdge\0" -Name 'FilterFullPath' -Type 'String' -Value (Join-Path $script:EdgeDir 'Application\msedge.exe')
    Set-RegistryValueSafe -Path "$ifeoEdge\0" -Name 'Debugger' -Type 'String' -Value $dbg
    foreach ($cls in @($protoKey, $htmKey)) {
        Set-RegistryValueSafe -Path $cls -Name 'NoOpenWith' -Type 'String' -Value ''
        Set-RegistryValueSafe -Path "$cls\shell\open\command" -Name '(Default)' -Type 'String' -Value "$dbg `"%1`""
    }
    Set-RegistryValueSafe -Path $protoKey -Name 'URL Protocol' -Type 'String' -Value ''
    Write-FckLog -Level 'APPLY' -Message "INSTALL OpenWebSearch redirector ($cmdPath) + IFEO + microsoft-edge:/MSEdgeHTM" -LogFile $LogFile -Silent:$Silent
}
