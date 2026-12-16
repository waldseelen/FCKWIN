# One value per transaction. Never deserialize a write destination from a journal.
function Stop-Fck($Code, $Message, $Cause = $null) {
    $errorObject = [InvalidOperationException]::new("$Code - $Message", $Cause)
    $errorObject.Data['code'] = $Code
    throw $errorObject
}

function Get-FckHive($Item) {
    if ($Item.Path.StartsWith('HKCU:\')) { return [Microsoft.Win32.Registry]::CurrentUser }
    if ($Item.Path.StartsWith('HKLM:\')) { return [Microsoft.Win32.Registry]::LocalMachine }
    Stop-Fck INVALID_HIVE $Item.Path
}

function Read-FckValue($Item) {
    if ($Item -isnot [hashtable] -and $Item.PSObject.Properties['Service']) { return Read-FckService $Item.Service }
    if ($Item -isnot [hashtable] -and $Item.PSObject.Properties['TaskPath']) { return Read-FckTask $Item.TaskPath $Item.Task }
    $key = (Get-FckHive $Item).OpenSubKey($Item.Path.Substring(6))
    try {
        if (!$key -or $key.GetValueNames() -notcontains $Item.Name) {
            return [pscustomobject]@{ Kind='Absent'; Data=$null }
        }
        $kind = $key.GetValueKind($Item.Name).ToString()
        $data = $key.GetValue($Item.Name, $null, 'DoNotExpandEnvironmentNames')
        if ($null -eq $data) { Stop-Fck READ_FAILED $Item.Name }
        return [pscustomobject]@{ Kind=$kind; Data=$data }
    } finally { if ($key) { $key.Dispose() } }
}

function Test-FckEqual($Left, $Right) {
    return ($Left.Kind -ceq $Right.Kind -and [string]$Left.Data -ceq [string]$Right.Data)
}

function Assert-FckValue($Value) {
    switch -CaseSensitive ($Value.Kind) {
        'Absent' { if ($null -eq $Value.Data) { return } }
        'DWord' {
            if (($Value.Data -is [int] -or $Value.Data -is [long]) -and
                $Value.Data -ge [int]::MinValue -and $Value.Data -le [int]::MaxValue) { return }
        }
        'String' { if ($Value.Data -is [string]) { return } }
        'ExpandString' { if ($Value.Data -is [string]) { return } }
        'Service' { if ($Value.Data -cin 'Automatic','AutomaticDelayed','Manual','Disabled','Boot','System') { return } }
        'Task' { if ($Value.Data -cin 'Enabled','Disabled') { return } }
    }
    Stop-Fck UNSUPPORTED_VALUE $Value.Kind
}

function Write-FckValue($Item, $Value) {
    Assert-FckValue $Value
    if ($Item -isnot [hashtable] -and $Item.PSObject.Properties['Service']) { return Write-FckService $Item.Service $Value }
    if ($Item -isnot [hashtable] -and $Item.PSObject.Properties['TaskPath']) { return Write-FckTask $Item.TaskPath $Item.Task $Value }
    $key = (Get-FckHive $Item).CreateSubKey($Item.Path.Substring(6))
    try {
        if ($Value.Kind -eq 'Absent') { $key.DeleteValue($Item.Name, $false) }
        else {
            $data = $Value.Data
            if ($Value.Kind -eq 'DWord') { $data = [int]$data }
            $key.SetValue($Item.Name, $data, $Value.Kind)
        }
        $key.Flush()
    } finally { $key.Dispose() }
}

function Get-FckJournalKey($Item) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $identity = ($Item.Path + '|' + $Item.Name).ToUpperInvariant()
        $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($identity))
        return [pscustomobject]@{
            Path = $Item.Path.Substring(0,6) + 'Software\FCKWIN\JournalV1'
            Name = [BitConverter]::ToString($hash).Replace('-','')
        }
    } finally { $sha.Dispose() }
}

function Read-FckJournal($Item) {
    $raw = Read-FckValue (Get-FckJournalKey $Item)
    if ($raw.Kind -eq 'Absent') { return $null }
    if ($raw.Kind -ne 'String') { Stop-Fck BAD_JOURNAL $Item.Id }
    try {
        $record = ConvertFrom-Json -InputObject $raw.Data -ErrorAction Stop
        $valid = $record.Path -ceq $Item.Path -and $record.Name -ceq $Item.Name -and
            $record.Status -cin 'Pending','Applied','Restoring','Restored'
        if ($valid) { Assert-FckValue $record.Before; Assert-FckValue $record.After }
    } catch { Stop-Fck BAD_JOURNAL "$($Item.Id). Use -Forget to discard it." $_.Exception }
    if (!$valid) { Stop-Fck BAD_JOURNAL "$($Item.Id). Use -Forget to discard it." }
    return $record
}

# Recovery for CONFLICT/BAD_JOURNAL dead ends: drop the backup, never touch the live value.
function Remove-FckJournal($Item, [switch]$Preview) {
    $key = Get-FckJournalKey $Item
    if ((Read-FckValue $key).Kind -eq 'Absent') { return 'No active backup' }
    if ($Preview) { return 'Would discard the backup. The current value stays; Undo will no longer be possible.' }
    Write-FckValue $key ([pscustomobject]@{ Kind='Absent'; Data=$null })
    if ((Read-FckValue $key).Kind -ne 'Absent') { Stop-Fck VERIFY_FAILED $Item.Id }
    return 'Backup discarded'
}

function Save-FckJournal($Item, $Record, $Status) {
    $Record.Status = $Status
    $key = Get-FckJournalKey $Item
    $value = [pscustomobject]@{ Kind='String'; Data=($Record | ConvertTo-Json -Compress -Depth 6) }
    Write-FckValue $key $value
    if (!(Test-FckEqual (Read-FckValue $key) $value)) { Stop-Fck BACKUP_FAILED $Item.Id }
}

function Invoke-FckTransaction($Item, [switch]$Restore, [switch]$Preview) {
    $current = Read-FckValue $Item
    Assert-FckValue $current
    $record = Read-FckJournal $Item
    $target = $Item.Target
    Assert-FckValue $target
    if ($Restore) {
        if (!$record -or $record.Status -eq 'Restored') { return 'No active backup' }
        $target = $record.Before
        if (!(Test-FckEqual $current $record.After) -and !(Test-FckEqual $current $target)) {
            Stop-Fck CONFLICT 'Value changed outside FCKWIN. Restore refused. Use -Forget to keep the current value.'
        }
        $start = 'Restoring'
        $end = 'Restored'
    } else {
        if ($record -and $record.Status -ne 'Restored') {
            if ($record.Status -ne 'Applied') { Stop-Fck INTERRUPTED 'Use Undo to reconcile the journal.' }
            if ((Test-FckEqual $current $target) -and (Test-FckEqual $record.After $target)) { return 'Unchanged' }
            Stop-Fck CONFLICT 'Active backup exists. Undo it, or use -Forget to keep the current value.'
        }
        if (Test-FckEqual $current $target) { return 'Unchanged' }
        $record = [pscustomobject]@{
            Path=$Item.Path; Name=$Item.Name; Before=$current; After=$target
            Status='Pending'; StartedUtc=[DateTime]::UtcNow.ToString('o')
        }
        $start = 'Pending'
        $end = 'Applied'
    }
    if ($Preview) { return "Would set $($target.Kind) [$($target.Data)]" }
    Save-FckJournal $Item $record $start
    if (!(Test-FckEqual (Read-FckValue $Item) $current)) { Stop-Fck CONFLICT $Item.Id }
    if (!(Test-FckEqual $current $target)) { Write-FckValue $Item $target }
    if (!(Test-FckEqual (Read-FckValue $Item) $target)) { Stop-Fck VERIFY_FAILED $Item.Id }
    Save-FckJournal $Item $record $end
    return $end
}

# Watchdog v2: rewrite the catalog target over drift. Before stays untouched so Undo still restores it.
function Invoke-FckReassert($Item, [switch]$Preview) {
    $record = Read-FckJournal $Item
    if (!$record -or $record.Status -ne 'Applied') { return 'Not guarded' }
    if (!(Test-FckEqual $record.After $Item.Target)) { Stop-Fck CONFLICT "$($Item.Id): backup target differs from catalog." }
    $current = Read-FckValue $Item
    if (Test-FckEqual $current $Item.Target) { return 'OK' }
    Assert-FckValue $current
    if ($Preview) { return "Drift $($current.Kind) [$($current.Data)]. Would reassert." }
    Write-FckValue $Item $Item.Target
    if (!(Test-FckEqual (Read-FckValue $Item) $Item.Target)) { Stop-Fck VERIFY_FAILED $Item.Id }
    return 'Reasserted'
}

# Guard a value that is already at target (e.g. set by v1). Its prior value is unknown: for a policy value
# "absent" is the true Windows default; for anything else Undo must not delete it, so it keeps the value.
function Invoke-FckAdopt($Item, [switch]$Preview) {
    $record = Read-FckJournal $Item
    if ($record -and $record.Status -ne 'Restored') { return "Already tracked ($($record.Status))" }
    if (!(Test-FckEqual (Read-FckValue $Item) $Item.Target)) { return 'Not at target. Use -Apply.' }
    $policy = $Item.Path.IndexOf('\Policies\', [StringComparison]::OrdinalIgnoreCase) -ge 0
    $default = $Item.PSObject.Properties['Default']
    $before = if ($default) { $default.Value } elseif ($policy) { [pscustomobject]@{ Kind='Absent'; Data=$null } } else { $Item.Target }
    if ($Preview) {
        if ($default) { return "Would adopt. Undo restores the Windows default ($($default.Value.Data))." }
        if ($policy) { return 'Would adopt. Undo removes the policy (Windows default).' }
        return 'Would adopt. Prior value unknown: Undo keeps the current value and stops guarding.'
    }
    $record = [pscustomobject]@{
        Path=$Item.Path; Name=$Item.Name; Before=$before
        After=$Item.Target; Status='Pending'; StartedUtc=[DateTime]::UtcNow.ToString('o'); Adopted=$true
    }
    Save-FckJournal $Item $record 'Applied'
    return 'Adopted'
}
