function Get-FckWatchdog {
    $scheduler = New-Object -ComObject Schedule.Service
    $scheduler.Connect()
    try {
        $folder = $scheduler.GetFolder('\FCKWIN')
        $task = $folder.GetTask('SelfHeal')
    } catch {
        $cause = $_.Exception.GetBaseException()
        if ($cause.HResult -in -2147024894,-2147024893) { return $null }
        # E_ACCESSDENIED: standard users cannot read a SYSTEM task. State is unknown, not absent.
        if ($cause.HResult -eq -2147024891) { return [pscustomobject]@{ Denied=$true; Known=$false; Enabled=$null; State=$null } }
        throw
    }
    $definition = $task.Definition
    $actions = $definition.Actions
    $expected = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "C:\ProgramData\FCKWIN\fckwin.ps1" -Apply -Silent'
    $known = $actions.Count -eq 1 -and $actions.Item(1).Type -eq 0 -and
        $actions.Item(1).Path -eq "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -and
        $actions.Item(1).Arguments -eq $expected -and
        $definition.Principal.UserId -in 'SYSTEM','NT AUTHORITY\SYSTEM','S-1-5-18'
    return [pscustomobject]@{
        Denied=$false; Folder=$folder; Task=$task; Known=$known; Enabled=$task.Enabled
        State=$task.State; NextRun=$task.NextRunTime; LastResult=$task.LastTaskResult
        Account=$definition.Principal.UserId; Triggers=@($definition.Triggers | ForEach-Object { $_.Type })
    }
}

function Show-FckWatchdog($Info) {
    if (!$Info) { Write-Host 'Watchdog task absent.' }
    elseif ($Info.Denied) { Write-Warning 'Watchdog state unknown: run elevated to inspect \FCKWIN\SelfHeal.' }
    else {
        Write-Host "Watchdog \FCKWIN\SelfHeal | Recognized=$($Info.Known) | Enabled=$($Info.Enabled) | State=$($Info.State)"
        Write-Host "  Account=$($Info.Account) | Next=$($Info.NextRun) | Last result=$($Info.LastResult)"
        Write-Host "  Triggers=$($Info.Triggers -join ',') (0 event, 2 daily, 9 logon)"
        if ($Info.Enabled) { Write-Warning 'Legacy enforcement can reapply settings independently of this profile.' }
    }
    Write-Host "Deployment present: $(Test-Path -LiteralPath 'C:\ProgramData\FCKWIN\fckwin.ps1')"
}

function Assert-FckWatchdogIdle {
    $info = Get-FckWatchdog
    if ($info -and $info.Denied) {
        Stop-Fck WATCHDOG_UNKNOWN 'Cannot verify the legacy SYSTEM task. Run -Audit elevated once, then pause it if enabled.'
    }
    if ($info -and ($info.Enabled -or $info.State -in 2,4)) {
        Stop-Fck ACTIVE_WATCHDOG 'Review and pause the existing task before changing settings.'
    }
}

function Invoke-FckWatchdogControl($Operation, [switch]$Preview) {
    $info = Get-FckWatchdog
    Show-FckWatchdog $info
    if (!$info) { return }
    if ($info.Denied) { Stop-Fck ADMIN_REQUIRED 'Task controls need an elevated session.' }
    if (!$info.Known) { Stop-Fck UNKNOWN_TASK 'Task identity mismatch.' }
    if ($info.State -in 2,4) { Stop-Fck TASK_BUSY 'Wait for the queued or running task to finish.' }
    if ($Operation -eq 'Pause' -and !$info.Enabled) { return }
    if ($Operation -eq 'Remove' -and $info.Enabled) { Stop-Fck PAUSE_FIRST 'Pause before removal.' }
    Write-Host "$Operation legacy SYSTEM task | Admin | No automatic Undo. Deployment and backups remain."
    if ($Preview) { return }
    Confirm-FckChange $Operation
    $fresh = Get-FckWatchdog
    if (!$fresh -or !$fresh.Known -or $fresh.State -in 2,4 -or $fresh.Enabled -ne $info.Enabled) {
        Stop-Fck TASK_CHANGED 'Review the current task again.'
    }
    if ($Operation -eq 'Pause') { $fresh.Task.Enabled = $false }
    else { $fresh.Folder.DeleteTask('SelfHeal',0) }
    $after = Get-FckWatchdog
    if (($Operation -eq 'Pause' -and (!$after -or $after.Enabled)) -or
        ($Operation -eq 'Remove' -and $after)) { Stop-Fck VERIFY_FAILED $Operation }
    Show-FckWatchdog $after
}
