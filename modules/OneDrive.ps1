# FCKWIN Module: OneDrive (Full purge, cloud-safe Shell Folder localization, CLSID cleanup, DisableFileSync)

Set-StrictMode -Version Latest

$script:OdClsid     = '{018D5C66-4533-4307-9B53-224DE2ED1FE6}'
$script:OdNsPath    = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Desktop\NameSpace\$script:OdClsid"
$script:OdClsidCr   = "Registry::HKEY_CLASSES_ROOT\CLSID\$script:OdClsid"
$script:OdClsidWow  = "Registry::HKEY_CLASSES_ROOT\WOW6432Node\CLSID\$script:OdClsid"
$script:UsfPath     = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
$script:SfPath      = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders'

function Test-CloudOnlyFile {
    param([Parameter(Mandatory)][System.IO.FileInfo]$File)
    $attrs = [int]$File.Attributes
    # FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS (0x400000) or OFFLINE (0x1000)
    return (($attrs -band 0x400000) -ne 0) -or (($attrs -band 0x1000) -ne 0)
}

function Test-OneDrive {
    param([Parameter(Mandatory)]$Context)
    $items = @()
    $items += Test-PolicyEntries -Context $Context -ModuleName 'oneDrive'

    if (Get-Process -Name 'OneDrive' -ErrorAction SilentlyContinue) {
        $items += 'OneDrive.exe process is running'
    }
    foreach ($exe in @(
        (Join-Path $env:SystemRoot 'System32\OneDriveSetup.exe'),
        (Join-Path $env:SystemRoot 'SysWOW64\OneDriveSetup.exe')
    )) {
        if (Test-Path -LiteralPath $exe) { $items += "OneDriveSetup present: $exe" }
    }
    if (Test-Path -LiteralPath $script:OdNsPath) {
        $items += 'OneDrive Explorer NameSpace CLSID present'
    }
    if ($Context.Profile.modules.oneDrive.localizeShellFolders) {
        foreach ($k in @('Desktop', 'Personal', 'My Pictures')) {
            $v = Get-RegistryValueSafe -Path $script:UsfPath -Name $k
            if ($v.Exists -and ([string]$v.Value -like '*OneDrive*')) {
                $items += "User Shell Folder [$k] still points to OneDrive: $($v.Value)"
            }
        }
    }
    return (New-FckAuditResult -Module 'OneDrive' -Items $items)
}

function Invoke-OneDrive {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.oneDrive
    $applied = 0; $skipped = 0; $errors = @()

    $polRes = Invoke-PolicyEntries -Context $Context -ModuleName 'oneDrive' -DryRun:$DryRun
    $applied += $polRes.Applied; $skipped += $polRes.Skipped

    # 1. Kill and uninstall OneDrive
    $setups = @(@(
        (Join-Path $env:SystemRoot 'System32\OneDriveSetup.exe'),
        (Join-Path $env:SystemRoot 'SysWOW64\OneDriveSetup.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ })

    if ($setups.Count -gt 0 -or (Get-Process -Name 'OneDrive' -ErrorAction SilentlyContinue)) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message 'KILL OneDrive.exe & run OneDriveSetup.exe /uninstall' -LogFile $Context.LogFile -Silent:$Context.Silent
        } else {
            Get-Process -Name 'OneDrive' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            foreach ($s in $setups) {
                & $s /uninstall 2>$null | Out-Null
            }
            Get-ScheduledTask -TaskName 'OneDrive*' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue
            Remove-RegistryValueSafe -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'OneDrive' | Out-Null
            Remove-RegistryValueSafe -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'OneDriveSetup' | Out-Null
        }
        $applied++
    }

    # 2. Localize User Shell Folders & Shell Folders (cloud-safe move)
    if ($cfg.localizeShellFolders) {
        $map = @(
            @{ Name = 'Desktop';     Expand = '%USERPROFILE%\Desktop';   Folder = 'Desktop' },
            @{ Name = 'Personal';    Expand = '%USERPROFILE%\Documents'; Folder = 'Documents' },
            @{ Name = 'My Pictures'; Expand = '%USERPROFILE%\Pictures';  Folder = 'Pictures' }
        )
        $odRoot = Join-Path $env:USERPROFILE 'OneDrive'
        $conflictRoot = Join-Path $env:USERPROFILE 'OneDrive_Conflicts'

        foreach ($m in $map) {
            $cur = Get-RegistryValueSafe -Path $script:UsfPath -Name $m.Name
            if ($cur.Exists -and ([string]$cur.Value -like '*OneDrive*')) {
                $localTarget = Join-Path $env:USERPROFILE $m.Folder
                if ($DryRun) {
                    Write-FckLog -Level 'DRYRUN' -Message "LOCALIZE Shell Folder [$($m.Name)] -> $($m.Expand)" -LogFile $Context.LogFile -Silent:$Context.Silent
                } else {
                    if (-not (Test-Path -LiteralPath $localTarget)) {
                        New-Item -ItemType Directory -Path $localTarget -Force | Out-Null
                    }
                    $srcDir = Join-Path $odRoot $m.Folder
                    if (Test-Path -LiteralPath $srcDir) {
                        Get-ChildItem -LiteralPath $srcDir -File -ErrorAction SilentlyContinue | ForEach-Object {
                            if (Test-CloudOnlyFile -File $_) {
                                Write-FckLog -Level 'WARN' -Message "Skipped cloud-only file: $($_.FullName)" -LogFile $Context.LogFile -Silent:$Context.Silent
                                return
                            }
                            $dest = Join-Path $localTarget $_.Name
                            if (Test-Path -LiteralPath $dest) {
                                if (-not (Test-Path -LiteralPath $conflictRoot)) { New-Item -ItemType Directory -Path $conflictRoot -Force | Out-Null }
                                $dest = Join-Path $conflictRoot $_.Name
                            }
                            Move-Item -LiteralPath $_.FullName -Destination $dest -ErrorAction SilentlyContinue
                        }
                    }
                    Set-RegistryValueSafe -Path $script:UsfPath -Name $m.Name -Type 'ExpandString' -Value $m.Expand
                    Set-RegistryValueSafe -Path $script:SfPath  -Name $m.Name -Type 'String' -Value $localTarget
                }
                $applied++
            }
        }
    }

    # 3. Remove Explorer CLSID & Namespace
    foreach ($p in @($script:OdNsPath, $script:OdClsidCr, $script:OdClsidWow, 'HKCU:\Software\Microsoft\OneDrive')) {
        if (Test-Path -LiteralPath $p) {
            if ($DryRun) {
                Write-FckLog -Level 'DRYRUN' -Message "DELETE REG KEY $p" -LogFile $Context.LogFile -Silent:$Context.Silent
            } else {
                Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
            }
            $applied++
        }
    }

    # 4. Clean OneDriveSetup from Default User Run key
    Invoke-WithDefaultUserHive -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent -Action {
        param($psRoot)
        $runKey = "$psRoot\Software\Microsoft\Windows\CurrentVersion\Run"
        Remove-RegistryValueSafe -Path $runKey -Name 'OneDriveSetup' | Out-Null
    }

    return (New-FckActionResult -Module 'OneDrive' -Applied $applied -Skipped $skipped -Errors $errors)
}

function Undo-OneDrive {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $reverted = Undo-PolicyEntries -Context $Context -ModuleName 'oneDrive' -DryRun:$DryRun
    if (-not $DryRun) {
        Write-FckLog -Level 'INFO' -Message 'OneDrive policies reverted. Reinstall via: winget install Microsoft.OneDrive' -LogFile $Context.LogFile -Silent:$Context.Silent
    }
    return (New-FckActionResult -Module 'OneDrive' -Applied $reverted)
}
