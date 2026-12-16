# Apply or Undo a whole profile with one confirmation. Each item is still its own transaction.

# Preview one item. State: Change | Unchanged | Kept | NeedsAdmin | Pinned | Conflict | Error.
function Get-FckBatchPlan($Items, [bool]$Reverse) {
    foreach ($item in $Items) {
        $before = $null
        try {
            $before = Read-FckValue $item
            # Undo without a journal record answers 'No active backup': no restore value is ever invented.
            $note = Invoke-FckTransaction $item -Restore:$Reverse -Preview
            # A value the user deliberately undid stays undone; re-apply it with -Action.
            $record = if (!$Reverse) { Read-FckJournal $item }
            $state = if ($note -cnotlike 'Would set*') { 'Unchanged' }
                     elseif ($record -and $record.Status -ceq 'Restored') { 'Kept' }
                     elseif ($item.NeedsAdmin -and !(Test-IsAdmin)) { 'NeedsAdmin' }
                     elseif ($Reverse -and $item.Pinned -cne 'No') { 'Pinned' }
                     else { 'Change' }
            if ($state -ceq 'NeedsAdmin') { $note = 'Skipped: needs elevation' }
            if ($state -ceq 'Kept') { $note = 'Skipped: you undid this. Re-apply it with -Action.' }
            if ($state -ceq 'Pinned') { $note = 'Skipped: local Group Policy may re-apply it. Undo it with -Action.' }
        } catch {
            $state = if ($_.Exception.Data['code'] -ceq 'CONFLICT') { 'Conflict' } else { 'Error' }
            $note = "Skipped: $($_.Exception.Message)"
        }
        [pscustomobject]@{ Item=$item; State=$state; Note=$note; Before=$before }
    }
}

function Invoke-FckBatch($Items, [bool]$Reverse, [bool]$Preview, $Token) {
    $plan = @(Get-FckBatchPlan $Items $Reverse)
    foreach ($row in $plan) { Write-Host "[$($row.Item.Id)] $($row.Item.Risk) | $($row.Item.Impact) | $($row.Note)" }
    $count = @{}
    foreach ($state in 'Change','Unchanged','Kept','NeedsAdmin','Pinned','Conflict','Error') {
        $count[$state] = @($plan | Where-Object { $_.State -ceq $state }).Count
    }
    Write-Host ("$Token | will change $($count.Change) | unchanged $($count.Unchanged) | skipped: undone by you $($count.Kept), needs admin " +
        "$($count.NeedsAdmin), pinned $($count.Pinned), conflict $($count.Conflict), error $($count.Error)")
    $failed = $count.Error
    $done = 0
    $ready = @($plan | Where-Object { $_.State -ceq 'Change' })
    if (!$Preview -and $ready.Count) {
        Confirm-FckChange $Token
        Assert-FckWatchdogIdle
        foreach ($row in $ready) {
            $item = $row.Item
            try {
                $lock = Enter-FckLock (Get-FckLockScope $item)
                try {
                    Assert-FckWatchdogIdle  # a trigger may fire during a long batch
                    if (!(Test-FckEqual $row.Before (Read-FckValue $item))) { Stop-Fck CONFLICT $item.Id }
                    Write-Host "[$($item.Id)] $(Invoke-FckTransaction $item -Restore:$Reverse)"
                    $done++
                } finally { Exit-FckLock $lock }
            } catch {
                $failed++
                Write-Warning "[$($item.Id)] $($_.Exception.Message)"
            }
        }
        Write-Host "$Token finished | changed $done | failed $failed"
    }
    if ($failed) { Stop-Fck INCOMPLETE "$failed items failed." }
}
