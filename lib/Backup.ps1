# FCKWIN Core Library: Pre-Apply Baseline Backup (.reg + JSON state snapshot + optional Restore Point)

Set-StrictMode -Version Latest

function Invoke-FckBaselineBackup {
    param(
        [Parameter(Mandatory)]$Context,
        [switch]$DryRun
    )
    $statePath = Join-Path $Context.BackupDir 'baseline-state.json'
    if (Test-Path -LiteralPath $statePath) {
        return $false
    }
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "BACKUP: Create baseline snapshot at $statePath and export touched registry trees." -LogFile $Context.LogFile -Silent:$Context.Silent
        return $true
    }

    $regDir = Join-Path $Context.BackupDir 'reg'
    if (-not (Test-Path -LiteralPath $regDir)) {
        New-Item -ItemType Directory -Path $regDir -Force | Out-Null
    }

    if ($Context.Profile.backup.exportRegistryBeforeApply) {
        $trees = @(
            @{ Name = 'HKLM_Policies_MS.reg';       Key = 'HKLM\SOFTWARE\Policies\Microsoft' },
            @{ Name = 'HKCU_Policies_MS.reg';       Key = 'HKCU\SOFTWARE\Policies\Microsoft' },
            @{ Name = 'HKCU_CDM.reg';               Key = 'HKCU\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' },
            @{ Name = 'HKCU_UserShellFolders.reg';  Key = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' },
            @{ Name = 'HKLM_EdgeUpdate.reg';        Key = 'HKLM\SOFTWARE\Microsoft\EdgeUpdate' }
        )
        foreach ($t in $trees) {
            $outFile = Join-Path $regDir $t.Name
            Invoke-NativeSafe -FilePath 'reg.exe' -ArgumentList @('export', $t.Key, $outFile, '/y') | Out-Null
        }
    }

    $svcState = @{}
    foreach ($s in $Context.ServicesTasks.services) {
        $mode = Get-ServiceStartModeSafe -Name $s.name
        if ($null -ne $mode) {
            $svcState[$s.name] = $mode
        }
    }

    $taskState = @{}
    foreach ($t in $Context.ServicesTasks.scheduledTasks) {
        $tasks = Get-ScheduledTask -TaskPath $t.path -TaskName $t.pattern -ErrorAction SilentlyContinue
        foreach ($tk in $tasks) {
            $full = "$($tk.TaskPath)$($tk.TaskName)"
            $taskState[$full] = [string]$tk.State
        }
    }

    $snapshot = [PSCustomObject]@{
        createdAt      = (Get-Date).ToString('o')
        osBuild        = $Context.OsInfo.BuildNumber
        displayVersion = $Context.OsInfo.DisplayVersion
        services       = $svcState
        scheduledTasks = $taskState
    }
    Write-Utf8NoBom -Path $statePath -Content ($snapshot | ConvertTo-Json -Depth 6)
    Write-FckLog -Level 'INFO' -Message "Baseline snapshot saved: $statePath" -LogFile $Context.LogFile -Silent:$Context.Silent

    if ($Context.Profile.backup.createRestorePoint) {
        try {
            Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
            Checkpoint-Computer -Description 'FCKWIN Pre-Apply Baseline' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
            Write-FckLog -Level 'INFO' -Message 'System Restore Point created.' -LogFile $Context.LogFile -Silent:$Context.Silent
        } catch {
            Write-FckLog -Level 'WARN' -Message "Restore Point skipped: $($_.Exception.Message)" -LogFile $Context.LogFile -Silent:$Context.Silent
        }
    }
    return $true
}

function Get-FckBaselineState {
    param([Parameter(Mandatory)]$Context)
    $statePath = Join-Path $Context.BackupDir 'baseline-state.json'
    if (-not (Test-Path -LiteralPath $statePath)) { return $null }
    return (Read-JsonFile -Path $statePath)
}
