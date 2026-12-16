# Watchdog v2. Guards only values the user applied or adopted; write targets always come from the catalog.
$script:GuardRoot = Join-Path $env:ProgramFiles 'FCKWIN'
$script:GuardArgs = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}\fckwin.ps1" -Guard {1}'
$script:AdminSids = 'S-1-5-18','S-1-5-32-544','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'

function Test-FckElevated { (Test-IsSystemAccount) -or (Test-IsAdmin) }

# Machine lock is admin/SYSTEM-only. A pre-existing lock must be owned by an admin SID or by us while
# elevated (covers the "object creator" owner policy), so another standard user cannot squat it.
function Enter-FckLock($Scope) {
    $created = $false
    if ($Scope -eq 'Machine') {
        if (!(Test-FckElevated)) { Stop-Fck ADMIN_REQUIRED 'Machine scope needs an elevated prompt.' }
        $sec = New-Object Security.AccessControl.MutexSecurity
        foreach ($sid in 'S-1-5-18','S-1-5-32-544') {
            $who = New-Object Security.Principal.SecurityIdentifier $sid
            $sec.AddAccessRule((New-Object Security.AccessControl.MutexAccessRule($who, 'FullControl', 'Allow')))
        }
        $lock = New-Object Threading.Mutex($false, 'Global\FCKWIN_V2_Machine', [ref]$created, $sec)
        $owner = $lock.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        if ($owner -notin $script:AdminSids -and $owner -ne $me) { $lock.Dispose(); Stop-Fck LOCK_SQUATTED "Lock owned by $owner." }
    } else {
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $lock = New-Object Threading.Mutex($false, "Local\FCKWIN_V2_User_$sid", [ref]$created)
    }
    try { $acquired = $lock.WaitOne(5000) } catch [Threading.AbandonedMutexException] { $acquired = $true }
    if (!$acquired) { $lock.Dispose(); Stop-Fck BUSY "Another FCKWIN $Scope operation is running." }
    return $lock
}

function Exit-FckLock($Lock) {
    if ($Lock) { $Lock.ReleaseMutex(); $Lock.Dispose() }
}

function Get-FckLockScope($Item) { if ($Item.Scope -eq 'Machine/Admin') { 'Machine' } else { 'User' } }

function Write-FckGuardLog($Scope, $Line) {
    $dir = if ($Scope -eq 'Machine') { "$script:GuardRoot\logs" } else { "$env:LOCALAPPDATA\FCKWIN" }
    $file = "$dir\guard-$Scope.log"
    [void][IO.Directory]::CreateDirectory($dir)
    if ([IO.File]::Exists($file) -and (Get-Item -LiteralPath $file).Length -gt 1MB) { Move-Item $file "$file.old" -Force }
    [IO.File]::AppendAllText($file, "$([DateTime]::UtcNow.ToString('o')) $Line`r`n")
}

# Anything a SYSTEM task loads or trusts must be owned and writable only by admins/SYSTEM/TrustedInstaller.
function Test-FckAcl($Object, $Rules, [int64]$Mask) {
    $owner = $Object.GetOwner([Security.Principal.SecurityIdentifier]).Value
    if ($owner -notin $script:AdminSids) { return "owned by $owner" }
    foreach ($rule in $Rules) {
        $sid = $rule.IdentityReference.Value
        if ($rule.AccessControlType -eq 'Allow' -and $sid -notin $script:AdminSids -and $sid -ne 'S-1-3-0' -and
            ([int64]$rule."$($Object.AccessRightType.Name)" -band $Mask)) { return "writable by $sid" }
    }
}

function Test-FckGuardAcl($Path) {
    $write = [int64][Security.AccessControl.FileSystemRights]'WriteData, AppendData, WriteExtendedAttributes, WriteAttributes, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
    foreach ($f in @(Get-Item -LiteralPath $Path) + @(Get-ChildItem -LiteralPath $Path -Recurse -Force)) {
        $acl = $f.GetAccessControl()
        $bad = Test-FckAcl $acl $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) ($write -bor 0x50000000)
        if ($bad) { return "$($f.FullName) $bad" }
    }
}

function Test-FckJournalAcl {
    $write = [int64][Security.AccessControl.RegistryRights]'SetValue, CreateSubKey, Delete, ChangePermissions, TakeOwnership'
    foreach ($k in 'HKLM:\SOFTWARE\FCKWIN', 'HKLM:\SOFTWARE\FCKWIN\JournalV1') {
        if (!(Test-Path -LiteralPath $k)) { continue }
        $acl = (Get-Item -LiteralPath $k).GetAccessControl()  # Get-Acl -LiteralPath fails on registry paths in PS 5.1
        $bad = Test-FckAcl $acl $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) ($write -bor 0x50000000)
        if ($bad) { return "$k $bad" }
    }
}

$script:GuardStarted = $false

function Invoke-FckGuard($Context, $Scope) {
    $script:GuardStarted = $true  # argument errors before this point are not logged
    if ($Scope -eq 'User' -and (Test-IsSystemAccount)) { Stop-Fck SYSTEM_BLOCKED 'User guard runs as the signed-in user.' }
    if ($Scope -eq 'Machine') {
        if (!(Test-FckElevated)) { Stop-Fck ADMIN_REQUIRED 'Machine guard.' }
        Assert-FckWatchdogIdle
        $bad = @((Test-FckJournalAcl), $(if ($PSScriptRoot.StartsWith($script:GuardRoot, 'OrdinalIgnoreCase')) { Test-FckGuardAcl $script:GuardRoot })) | Where-Object { $_ }
        if ($bad) { Stop-Fck UNSAFE_ACL ($bad -join '; ') }
    }
    $lock = Enter-FckLock $Scope
    $fixed = 0; $failed = 0
    try {
        foreach ($item in Get-FckActions $Context) {
            if ((Get-FckLockScope $item) -ne $Scope) { continue }
            try {
                $drift = Invoke-FckReassert $item -Preview
                if ($drift -like 'Drift*' -and $item.NeedsAdmin -and !(Test-FckElevated)) {
                    Write-FckGuardLog $Scope "NEEDS-ELEVATION $($item.Id) ($drift)"; continue
                }
                if ($drift -like 'Drift*' -and (Invoke-FckReassert $item) -eq 'Reasserted') {
                    $fixed++; Write-FckGuardLog $Scope "REASSERTED $($item.Id) ($drift)"
                }
            } catch { $failed++; Write-FckGuardLog $Scope "FAILED $($item.Id) $($_.Exception.Message)" }
        }
    } finally { Exit-FckLock $lock }
    Write-FckGuardLog $Scope "DONE reasserted=$fixed failed=$failed"
    if ($failed) { Stop-Fck INCOMPLETE "$failed guarded values failed." }
}

function Get-FckGuardTasks {
    foreach ($name in 'GuardMachine','GuardUser') {
        $t = Get-ScheduledTask -TaskPath '\FCKWIN\' -TaskName $name -ErrorAction SilentlyContinue
        [pscustomobject]@{ Name=$name; Task=$t; State=$(if ($t) { $t.State } else { 'Absent' }) }
    }
}

function Remove-FckGuardTasks {
    foreach ($g in Get-FckGuardTasks) {
        if (!$g.Task) { continue }
        Stop-ScheduledTask -InputObject $g.Task -ErrorAction Stop
        Unregister-ScheduledTask -InputObject $g.Task -Confirm:$false -ErrorAction Stop
    }
}

function Assert-FckGuardChange($Verb) {
    if (!(Test-IsAdmin)) { Stop-Fck ADMIN_REQUIRED "$Verb needs an elevated prompt." }
    if ((Split-Path $PSScriptRoot).StartsWith($script:GuardRoot, 'OrdinalIgnoreCase')) {
        Stop-Fck INVALID_SOURCE "Run -$Verb from the repo, not the installed copy."
    }
}

function Install-FckGuard([switch]$Preview) {
    Write-Host "Install watchdog v2 | Admin | Copies FCKWIN to $script:GuardRoot and registers:"
    Write-Host '  \FCKWIN\GuardMachine  SYSTEM, HKLM values  | at logon, daily 03:30, after Windows Update (event 19)'
    Write-Host '  \FCKWIN\GuardUser     signed-in user, HKCU | at logon'
    Write-Host '  Only applied or adopted values are reasserted. Undo/Forget stops guarding a value. -RemoveGuard reverses this.'
    if ($Preview) { return }
    Assert-FckGuardChange 'InstallGuard'
    Assert-FckWatchdogIdle
    Confirm-FckChange 'InstallGuard'
    $src = Split-Path $PSScriptRoot
    $stage = "$script:GuardRoot.new"
    $lock = Enter-FckLock 'Machine'
    try {
        Remove-FckGuardTasks  # nothing may run old files while they are replaced
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
        [void][IO.Directory]::CreateDirectory($stage)
        Copy-Item "$src\fckwin.ps1" $stage
        foreach ($d in 'lib','modules','config') { Copy-Item "$src\$d" $stage -Recurse }
        $bad = Test-FckGuardAcl $stage
        if ($bad) { Remove-Item -LiteralPath $stage -Recurse -Force; Stop-Fck UNSAFE_ACL "$bad. Nothing registered." }
        if (Test-Path -LiteralPath $script:GuardRoot) { Remove-Item -LiteralPath $script:GuardRoot -Recurse -Force }
        Rename-Item -LiteralPath $stage -NewName (Split-Path $script:GuardRoot -Leaf)
        $bad = @((Test-FckGuardAcl $script:GuardRoot), (Test-FckJournalAcl)) | Where-Object { $_ }
        if ($bad) { Stop-Fck UNSAFE_ACL "$($bad -join '; '). Nothing registered." }
        $ps = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $wu = Get-CimClass -Namespace Root/Microsoft/Windows/TaskScheduler -ClassName MSFT_TaskEventTrigger |
            New-CimInstance -ClientOnly -Property @{ Enabled = $true; Delay = 'PT10M'; Subscription =
            '<QueryList><Query Id="0" Path="System"><Select Path="System">*[System[Provider[@Name=''Microsoft-Windows-WindowsUpdateClient''] and EventID=19]]</Select></Query></QueryList>' }
        $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
            -ExecutionTimeLimit (New-TimeSpan -Minutes 5) -RestartCount 2 -RestartInterval (New-TimeSpan -Minutes 5)
        $machine = @{
            Action = New-ScheduledTaskAction -Execute $ps -Argument ($script:GuardArgs -f $script:GuardRoot, 'Machine')
            Trigger = @((New-ScheduledTaskTrigger -AtLogOn), (New-ScheduledTaskTrigger -Daily -At '03:30'), $wu)
            Principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
        }
        $user = @{
            Action = New-ScheduledTaskAction -Execute $ps -Argument ($script:GuardArgs -f $script:GuardRoot, 'User')
            Trigger = New-ScheduledTaskTrigger -AtLogOn
            Principal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Limited
        }
        try {
            Register-ScheduledTask -TaskPath '\FCKWIN\' -TaskName 'GuardMachine' -Settings $set @machine | Out-Null
            Register-ScheduledTask -TaskPath '\FCKWIN\' -TaskName 'GuardUser' -Settings $set @user | Out-Null
        } catch { Remove-FckGuardTasks; throw }  # never leave the SYSTEM task registered alone
    } finally { Exit-FckLock $lock }
    $missing = @(Get-FckGuardTasks | Where-Object { !$_.Task })
    if ($missing) { Stop-Fck VERIFY_FAILED "Tasks missing: $($missing.Name -join ', ')" }
    Get-FckGuardTasks | ForEach-Object { Write-Host "  \FCKWIN\$($_.Name): $($_.State)" }
}

function Remove-FckGuard([switch]$Preview) {
    Write-Host "Remove watchdog v2 | Admin | Unregisters GuardMachine/GuardUser and deletes $script:GuardRoot. Backups (journal) stay."
    if ($Preview) { return }
    Assert-FckGuardChange 'RemoveGuard'
    Confirm-FckChange 'RemoveGuard'
    $lock = Enter-FckLock 'Machine'
    try {
        Remove-FckGuardTasks
        if (Test-Path -LiteralPath $script:GuardRoot) { Remove-Item -LiteralPath $script:GuardRoot -Recurse -Force }
    } finally { Exit-FckLock $lock }
    if (@(Get-FckGuardTasks | Where-Object Task) -or (Test-Path -LiteralPath $script:GuardRoot)) {
        Stop-Fck VERIFY_FAILED 'Guard still present.'
    }
    Write-Host 'Watchdog v2 removed.'
}
