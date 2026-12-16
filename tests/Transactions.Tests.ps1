# In-memory transaction tests. Read-FckValue/Write-FckValue are replaced, so no registry is touched.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path (Split-Path $PSScriptRoot) 'lib\Transactions.ps1')
. (Join-Path (Split-Path $PSScriptRoot) 'lib\Plan.ps1')

$script:Store = @{}
$script:FailOn = $null
function Read-FckValue($Item) {
    $k = "$($Item.Path)|$($Item.Name)"
    if ($script:Store.ContainsKey($k)) { return $script:Store[$k] }
    return [pscustomobject]@{ Kind='Absent'; Data=$null }
}
function Write-FckValue($Item, $Value) {
    Assert-FckValue $Value
    if ($script:FailOn -and (& $script:FailOn $Item $Value)) { $script:FailOn = $null; throw 'SIMULATED_CRASH' }
    $k = "$($Item.Path)|$($Item.Name)"
    if ($Value.Kind -eq 'Absent') { $script:Store.Remove($k) } else { $script:Store[$k] = $Value }
}

function Assert-Equal($Actual, $Expected, $Label) {
    if ($Actual -cne $Expected) { throw [InvalidOperationException]::new("TEST_FAILED $Label (got '$Actual', want '$Expected')") }
}
function Assert-Code($Block, $Code, $Label) {
    try { & $Block } catch { Assert-Equal $_.Exception.Data['code'] $Code $Label; return }
    throw [InvalidOperationException]::new("TEST_FAILED $Label (no error)")
}
function New-Item1 { [pscustomobject]@{ Id='t1'; Path='HKCU:\Software\T'; Name='V'; Target=[pscustomobject]@{Kind='DWord'; Data=1} } }
function Set-Live($Data) { $script:Store['HKCU:\Software\T|V'] = [pscustomobject]@{ Kind='DWord'; Data=$Data } }
function Get-Live { (Read-FckValue (New-Item1)) }
function Reset { $script:Store = @{}; $script:FailOn = $null }
function Test-IsJournal($Item) { $Item.Path -like '*FCKWIN\JournalV1' }

$i = New-Item1
$n = 0

Reset
Assert-Equal (Invoke-FckTransaction $i -Preview) 'Would set DWord [1]' 'Preview text'
Assert-Equal $script:Store.Count 0 'Preview writes nothing'; $n++

Assert-Equal (Invoke-FckTransaction $i) 'Applied' 'Fresh apply'
Assert-Equal (Get-Live).Data 1 'Target written'
Assert-Equal (Invoke-FckTransaction $i) 'Unchanged' 'Second apply is a no-op'
Assert-Equal (Invoke-FckTransaction $i -Restore) 'Restored' 'Undo'
Assert-Equal (Get-Live).Kind 'Absent' 'Undo restores Absent'
Assert-Equal (Invoke-FckTransaction $i -Restore) 'No active backup' 'Second undo is a no-op'
Assert-Equal (Invoke-FckTransaction $i) 'Applied' 'Re-apply after restore'; $n++

Reset; Set-Live 5
[void](Invoke-FckTransaction $i)
[void](Invoke-FckTransaction $i -Restore)
Assert-Equal (Get-Live).Data 5 'Undo restores prior custom value'; $n++

Reset; Set-Live 1
Assert-Equal (Invoke-FckTransaction $i) 'Unchanged' 'Already at target: no journal'
Assert-Equal (Invoke-FckTransaction $i -Restore) 'No active backup' 'Nothing to undo'; $n++

Reset
[void](Invoke-FckTransaction $i); Set-Live 7
Assert-Code { Invoke-FckTransaction $i -Restore } 'CONFLICT' 'Undo refuses external change'
Assert-Code { Invoke-FckTransaction $i } 'CONFLICT' 'Apply refuses over active backup'
Assert-Equal (Get-Live).Data 7 'External value untouched'; $n++

Reset
$script:FailOn = { param($it, $v) !(Test-IsJournal $it) }
try { [void](Invoke-FckTransaction $i) } catch { }
Assert-Code { Invoke-FckTransaction $i } 'INTERRUPTED' 'Crash before value write blocks Apply'
Assert-Equal (Invoke-FckTransaction $i -Restore) 'Restored' 'Undo reconciles crash before write'
Assert-Equal (Get-Live).Kind 'Absent' 'Prior state kept'; $n++

Reset; Set-Live 3
$script:FailOn = { param($it, $v) (Test-IsJournal $it) -and $v.Data -like '*"Status":"Applied"*' }
try { [void](Invoke-FckTransaction $i) } catch { }
Assert-Equal (Get-Live).Data 1 'Value written before crash'
Assert-Code { Invoke-FckTransaction $i } 'INTERRUPTED' 'Crash after write blocks Apply'
Assert-Equal (Invoke-FckTransaction $i -Restore) 'Restored' 'Undo reconciles crash after write'
Assert-Equal (Get-Live).Data 3 'Prior value restored'; $n++

Reset; Set-Live 3
[void](Invoke-FckTransaction $i)
$script:FailOn = { param($it, $v) (Test-IsJournal $it) -and $v.Data -like '*"Status":"Restored"*' }
try { [void](Invoke-FckTransaction $i -Restore) } catch { }
Assert-Code { Invoke-FckTransaction $i } 'INTERRUPTED' 'Interrupted undo blocks Apply'
Assert-Equal (Invoke-FckTransaction $i -Restore) 'Restored' 'Undo resumes'
Assert-Equal (Get-Live).Data 3 'Prior value after resumed undo'; $n++

Reset
$jk = Get-FckJournalKey $i
$script:Store["$($jk.Path)|$($jk.Name)"] = [pscustomobject]@{ Kind='String'; Data='{"Path":"HKLM:\\Evil","Name":"V","Status":"Applied"}' }
Assert-Code { Invoke-FckTransaction $i -Restore } 'BAD_JOURNAL' 'Journal for another value is rejected'
$script:Store["$($jk.Path)|$($jk.Name)"] = [pscustomobject]@{ Kind='DWord'; Data=1 }
Assert-Code { Invoke-FckTransaction $i } 'BAD_JOURNAL' 'Non-string journal is rejected'; $n++

$script:Store["$($jk.Path)|$($jk.Name)"] = [pscustomobject]@{ Kind='String'; Data='{not json' }
Assert-Code { Invoke-FckTransaction $i } 'BAD_JOURNAL' 'Malformed JSON maps to BAD_JOURNAL'
$script:Display = ''
function Write-Host($Object) { $script:Display += "$Object`n" }
$i | Add-Member Module 'T' -Force; $i | Add-Member Impact 'test' -Force; $i | Add-Member Scope 'Current user' -Force; $i | Add-Member Risk 'Low' -Force; $i | Add-Member Pinned 'No' -Force
Show-FckAction $i -History
Remove-Item Function:\Write-Host
Assert-Equal ($script:Display -match 'Backup unreadable') $true 'Forget display survives a corrupt journal'
Assert-Equal (Remove-FckJournal $i) 'Backup discarded' 'Forget clears a corrupt journal'
Assert-Equal (Invoke-FckTransaction $i) 'Applied' 'Apply works after Forget'; $n++

Reset
[void](Invoke-FckTransaction $i); Set-Live 7
Assert-Equal (Remove-FckJournal $i -Preview) 'Would discard the backup. The current value stays; Undo will no longer be possible.' 'Forget preview'
Assert-Equal (Remove-FckJournal $i) 'Backup discarded' 'Forget resolves CONFLICT'
Assert-Equal (Get-Live).Data 7 'Forget keeps the live value'
Assert-Equal (Remove-FckJournal $i) 'No active backup' 'Second Forget is a no-op'; $n++

Assert-Code { Assert-FckValue ([pscustomobject]@{ Kind='Binary'; Data=[byte[]](1) }) } 'UNSUPPORTED_VALUE' 'Binary refused'
Assert-Code { Assert-FckValue ([pscustomobject]@{ Kind='DWord'; Data=[long]4294967295 }) } 'UNSUPPORTED_VALUE' 'Out-of-range DWord refused'; $n++

Reset; Set-Live 3
Assert-Equal (Invoke-FckReassert $i) 'Not guarded' 'Guard ignores untracked values'
[void](Invoke-FckTransaction $i); Set-Live 9
Assert-Equal (Invoke-FckReassert $i -Preview) 'Drift DWord [9]. Would reassert.' 'Guard preview'
Assert-Equal (Get-Live).Data 9 'Guard preview writes nothing'
Assert-Equal (Invoke-FckReassert $i) 'Reasserted' 'Guard reasserts drift'
Assert-Equal (Invoke-FckReassert $i) 'OK' 'Guard is idempotent'
Assert-Equal (Invoke-FckTransaction $i -Restore) 'Restored' 'Undo after reassert'
Assert-Equal (Get-Live).Data 3 'Reassert kept the original Before'
Assert-Equal (Invoke-FckReassert $i) 'Not guarded' 'Undo stops guarding'; $n++

Reset; Set-Live 1
Assert-Equal (Invoke-FckAdopt $i -Preview) 'Would adopt. Prior value unknown: Undo keeps the current value and stops guarding.' 'Adopt preview (non-policy)'
Assert-Equal $script:Store.Count 1 'Adopt preview writes nothing'
Assert-Equal (Invoke-FckAdopt $i) 'Adopted' 'Adopt'
Assert-Equal (Invoke-FckAdopt $i) 'Already tracked (Applied)' 'Adopt is idempotent'
Set-Live 0
Assert-Equal (Invoke-FckReassert $i) 'Reasserted' 'Adopted value is guarded'
Assert-Equal (Invoke-FckTransaction $i -Restore) 'Restored' 'Undo adopted value'
Assert-Equal (Get-Live).Data 1 'Undo of adopted non-policy value keeps it'
Reset
$p = [pscustomobject]@{ Id='p1'; Path='HKLM:\SOFTWARE\Policies\T'; Name='V'; Target=[pscustomobject]@{Kind='DWord'; Data=1} }
$script:Store['HKLM:\SOFTWARE\Policies\T|V'] = [pscustomobject]@{ Kind='DWord'; Data=1 }
Assert-Equal (Invoke-FckAdopt $p) 'Adopted' 'Adopt policy value'
Assert-Equal (Invoke-FckTransaction $p -Restore) 'Restored' 'Undo adopted policy'
Assert-Equal (Read-FckValue $p).Kind 'Absent' 'Undo of adopted policy restores Windows default'
Reset; Set-Live 0
Assert-Equal (Invoke-FckAdopt $i) 'Not at target. Use -Apply.' 'Adopt refuses values off target'; $n++

Reset; [void](Invoke-FckTransaction $i)
$other = [pscustomobject]@{ Id='t1'; Path='HKCU:\Software\T'; Name='V'; Target=[pscustomobject]@{Kind='DWord'; Data=0} }
Assert-Code { Invoke-FckReassert $other } 'CONFLICT' 'Guard refuses when catalog target changed'; $n++

Reset
$sv = [pscustomobject]@{ Id='svc_X'; Path='HKLM:\SYSTEM\CurrentControlSet\Services\X'; Name='Start'
    Target=[pscustomobject]@{Kind='Service'; Data='Disabled'}; Default=[pscustomobject]@{Kind='Service'; Data='Automatic'} }
$script:Store['HKLM:\SYSTEM\CurrentControlSet\Services\X|Start'] = [pscustomobject]@{ Kind='Service'; Data='AutomaticDelayed' }
Assert-Equal (Invoke-FckTransaction $sv) 'Applied' 'Service apply'
Assert-Equal (Invoke-FckTransaction $sv -Restore) 'Restored' 'Service undo'
Assert-Equal (Read-FckValue $sv).Data 'AutomaticDelayed' 'Service undo keeps delayed start'
$script:Store['HKLM:\SYSTEM\CurrentControlSet\Services\X|Start'] = [pscustomobject]@{ Kind='Service'; Data='Disabled' }
Assert-Equal (Invoke-FckAdopt $sv -Preview) 'Would adopt. Undo restores the Windows default (Automatic).' 'Service adopt preview'
[void](Invoke-FckAdopt $sv)
Assert-Equal (Invoke-FckTransaction $sv -Restore) 'Restored' 'Undo adopted service'
Assert-Equal (Read-FckValue $sv).Data 'Automatic' 'Adopted service restores catalog default'
Assert-Code { Assert-FckValue ([pscustomobject]@{ Kind='Service'; Data='auto' }) } 'UNSUPPORTED_VALUE' 'Unknown start mode refused'; $n++

Reset
$tk = [pscustomobject]@{ Id='task_X'; Path='HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache\Tree\T'; Name='X'
    TaskPath='\T\'; Task='X'; Target=[pscustomobject]@{Kind='Task'; Data='Disabled'}; Default=[pscustomobject]@{Kind='Task'; Data='Enabled'} }
$script:Store["$($tk.Path)|X"] = [pscustomobject]@{ Kind='Task'; Data='Disabled' }
Assert-Equal (Invoke-FckAdopt $tk -Preview) 'Would adopt. Undo restores the Windows default (Enabled).' 'Task adopt preview'
[void](Invoke-FckAdopt $tk)
Assert-Equal (Invoke-FckTransaction $tk -Restore) 'Restored' 'Undo adopted task'
Assert-Equal (Read-FckValue $tk).Data 'Enabled' 'Adopted task restores enabled'
Assert-Equal (Invoke-FckTransaction $tk) 'Applied' 'Task apply'
Assert-Code { Assert-FckValue ([pscustomobject]@{ Kind='Task'; Data='enabled' }) } 'UNSUPPORTED_VALUE' 'Task state is case-sensitive'; $n++

# Batch: one confirmation, per-item transactions. Prompt, lock and elevation are stubbed.
. (Join-Path (Split-Path $PSScriptRoot) 'lib\Batch.ps1')
$script:Admin = $false; $script:Tokens = @(); $script:OnConfirm = $null; $script:Locks = 0; $script:Lines = @()
function Test-IsAdmin { $script:Admin }
function Confirm-FckChange($Expected) { $script:Tokens += $Expected; if ($script:OnConfirm) { & $script:OnConfirm } }
function Assert-FckWatchdogIdle { }
function Get-FckLockScope($Item) { 'User' }
function Enter-FckLock($Scope) { $script:Locks++; $Scope }
function Exit-FckLock($Lock) { $script:Locks-- }
function Write-Host($Object) { $script:Lines += [string]$Object }
function Write-Warning($Message) { $script:Lines += [string]$Message }
function New-BatchItem($Id, [bool]$NeedsAdmin = $false, $Pinned = 'No') {
    [pscustomobject]@{ Id=$Id; Path='HKCU:\Software\B'; Name=$Id; Target=[pscustomobject]@{Kind='DWord'; Data=1}
        Risk='Low'; Impact='test'; Scope='Current user'; NeedsAdmin=$NeedsAdmin; Pinned=$Pinned }
}
function Get-BatchData($Id) { (Read-FckValue (New-BatchItem $Id)).Data }
function Set-BatchData($Id, $Data) { $script:Store["HKCU:\Software\B|$Id"] = [pscustomobject]@{ Kind='DWord'; Data=$Data } }

Reset
$a = New-BatchItem 'a'; $b = New-BatchItem 'b'; $same = New-BatchItem 'same'; $adm = New-BatchItem 'adm' $true
$clash = New-BatchItem 'clash'; $bad = New-BatchItem 'bad'
Set-BatchData 'same' 1
[void](Invoke-FckTransaction $clash); Set-BatchData 'clash' 7
$jb = Get-FckJournalKey $bad
$script:Store["$($jb.Path)|$($jb.Name)"] = [pscustomobject]@{ Kind='DWord'; Data=1 }
$all = $a, $b, $same, $adm, $clash, $bad
Assert-Equal ((@(Get-FckBatchPlan $all $false) | ForEach-Object State) -join ',') 'Change,Change,Unchanged,NeedsAdmin,Conflict,Error' 'Batch classification'
$entries = $script:Store.Count
Assert-Code { Invoke-FckBatch $all $false $true 'Apply-Minimal' } 'INCOMPLETE' 'Preview error is reported as failure'
Assert-Equal $script:Store.Count $entries 'Batch preview writes nothing'
Assert-Equal $script:Tokens.Count 0 'Batch preview never prompts'
Assert-Equal ($script:Lines[-1]) 'Apply-Minimal | will change 2 | unchanged 1 | skipped: undone by you 0, needs admin 1, pinned 0, conflict 1, error 1' 'Batch summary'; $n++

Reset; $script:Lines = @()
$script:FailOn = { param($it, $v) $it.Name -ceq 'a' -and !(Test-IsJournal $it) }
Assert-Code { Invoke-FckBatch @($a, $b, $adm) $false $false 'Apply-Balanced' } 'INCOMPLETE' 'Batch exits non-zero on item failure'
Assert-Equal ($script:Tokens -join ',') 'Apply-Balanced' 'One confirmation with the profile token'
Assert-Equal (Get-BatchData 'b') 1 'Batch continues after a failed item'
Assert-Equal (Get-BatchData 'adm') $null 'Elevation-only item skipped'
Assert-Equal $script:Locks 0 'Every lock released'
Assert-Equal ($script:Lines[-1]) 'Apply-Balanced finished | changed 1 | failed 1' 'Final summary'; $n++

Reset; $script:Tokens = @()
[void](Invoke-FckTransaction $a); Set-BatchData 'b' 1
$pin = New-BatchItem 'pin' $false 'Yes'; [void](Invoke-FckTransaction $pin)
Invoke-FckBatch @($a, $b, $pin) $true $false 'Undo-Minimal'
Assert-Equal (Get-BatchData 'a') $null 'Batch undo restores journaled item'
Assert-Equal (Get-BatchData 'b') 1 'Batch undo leaves an un-journaled item alone'
Assert-Equal (Get-BatchData 'pin') 1 'Batch undo skips a pinned item'
$script:Tokens = @()
Invoke-FckBatch @($b) $true $false 'Undo-Minimal'
Assert-Equal $script:Tokens.Count 0 'Nothing to do: no prompt'; $n++

Reset
$script:OnConfirm = { Set-BatchData 'a' 9 }
Assert-Code { Invoke-FckBatch @($a, $b) $false $false 'Apply-Advanced' } 'INCOMPLETE' 'Change during the prompt fails that item'
Assert-Equal (Get-BatchData 'a') 9 'Stale item not overwritten'
Assert-Equal (Read-FckJournal $a) $null 'Stale item not journaled'
Assert-Equal (Get-BatchData 'b') 1 'Other item applied'; $n++
Reset
[void](Invoke-FckTransaction $a); [void](Invoke-FckTransaction $a -Restore)
Assert-Equal ((@(Get-FckBatchPlan @($a, $b) $false) | ForEach-Object State) -join ',') 'Kept,Change' 'Batch apply keeps values the user undid'
Assert-Equal ((@(Get-FckBatchPlan @($a) $true) | ForEach-Object State) -join ',') 'Unchanged' 'Batch undo of a restored value is a no-op'; $n++
Remove-Item Function:\Write-Host, Function:\Write-Warning

Write-Host "Transactions: $n groups passed"
