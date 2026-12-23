$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path $PSScriptRoot
function Assert-True($Condition, $Label) {
    if (!$Condition) { throw [InvalidOperationException]::new("TEST_FAILED $Label") }
}
Assert-True (!(Select-String -Path "$root\fckwin.bat" -Pattern 'RunAs')) 'No launcher elevation'
Assert-True (Select-String -Path "$root\fckwin.bat" -Pattern '-ExecutionPolicy Bypass' -SimpleMatch) 'Launcher survives default execution policy'
Assert-True (!(Select-String -Path "$root\fckwin.ps1" -Pattern 'Sync-WatchdogProfile')) 'No hidden sync'

& (Join-Path $PSScriptRoot 'Transactions.Tests.ps1')

# Catalog completeness: every described action must resolve from the current config.
. "$root\lib\Transactions.ps1"; . "$root\lib\Catalog.ps1"; . "$root\lib\Plan.ps1"
$actions = @(Get-FckActions (New-FckContext))
$regActions = @($actions | Where-Object { !$_.PSObject.Properties['Service'] -and !$_.PSObject.Properties['TaskPath'] -and $_.Id -cnotlike 'usvc_*' })
$tmplActions = @($actions | Where-Object { $_.Id -clike 'usvc_*' })
$taskActions = @($actions | Where-Object { $_.PSObject.Properties['TaskPath'] })
$svcActions = @($actions | Where-Object { $_.PSObject.Properties['Service'] })
Assert-True ($regActions.Count -eq 64) "Catalog has 64 registry actions (got $($regActions.Count))"
Assert-True ($svcActions.Count -gt 0 -and @($svcActions | Where-Object { $_.Service -eq 'Netlogon' -and $_.Risk -eq 'High' }).Count -le 1) "Service actions present ($($svcActions.Count))"
Assert-True (@($svcActions | Where-Object { (Read-FckValue $_).Kind -ne 'Service' }).Count -eq 0) 'Live service reads map to Service values'
Assert-True ((ConvertTo-FckStartMode 2 1) -eq 'AutomaticDelayed' -and (ConvertTo-FckStartMode 2 0) -eq 'Automatic' -and (ConvertTo-FckStartMode 4 $null) -eq 'Disabled') 'Start mode mapping'
Assert-True (@($regActions | Where-Object { $_.Path -match 'Defender|BitLocker|EdgeUpdate' }).Count -eq 0) 'No protected registry paths in catalog'
Assert-True (@($svcActions | Where-Object { $_.Service -in 'WinDefend','Sense','WdNisSvc','SecurityHealthService','wuauserv','UsoSvc','BITS','mpssvc','BFE' }).Count -eq 0) 'No security or update services in catalog'
Assert-True (@($taskActions | Where-Object { "$($_.TaskPath)$($_.Task)" -match 'Sqm-Tasks|SdbinstMergeDbTask|\\WindowsAI\\' }).Count -eq 0) 'No protected tasks in catalog'
Assert-True (@($taskActions | Where-Object { (Read-FckValue $_).Kind -ne 'Task' -or $_.Id -cnotmatch '^task_[A-Za-z0-9_.-]+$' }).Count -eq 0) 'Live task reads map to Task values with ASCII ids'
Assert-True (@($actions.Id | Group-Object | Where-Object Count -gt 1).Count -eq 0) 'Action ids unique'
Assert-True (@($actions | ForEach-Object { "$($_.Path)|$($_.Name)" } | Group-Object | Where-Object Count -gt 1).Count -eq 0) 'Journal keys (Path|Name) unique'
Assert-True (@($tmplActions | Where-Object { (Read-FckValue $_).Kind -ne 'DWord' -or $_.Default.Data -notin 2,3 }).Count -eq 0) 'User templates read as DWord with a real default'
Write-Host "Catalog: $($regActions.Count) registry + $($svcActions.Count) service + $($taskActions.Count) task + $($tmplActions.Count) user-template actions"

$ctx = New-FckContext; $ctx.Profile.modules.shellUX.taskbarEndTask = $false; $ctx.Profile.modules.performance.disableFastStartup = $false
Assert-True (@(Get-FckActions $ctx).Count -eq $actions.Count) 'Catalog independent of profile flags'

# Registry.pol parser: valid, truncated and bad-header vectors (temp files only).
$u = [Text.Encoding]::Unicode
$valid = [byte[]]([byte[]](0x50,0x52,0x65,0x67,1,0,0,0) + $u.GetBytes("[Software\Policies\T`0;V`0;") +
    [BitConverter]::GetBytes([uint32]4) + $u.GetBytes(';') + [BitConverter]::GetBytes([uint32]4) + $u.GetBytes(';') +
    [byte[]](0x10,0x27,0,0) + $u.GetBytes(']'))
$vectors = @(@{ B = $valid; Want = 'OK 10000' }, @{ B = $valid[0..($valid.Length - 3)]; Want = 'POL_PARSE' },
    @{ B = [byte[]](0x50,0x52,0x65,0x47,1,0,0,0); Want = 'POL_PARSE' })
foreach ($v in $vectors) {
    $f = [IO.Path]::GetTempFileName()
    try {
        [IO.File]::WriteAllBytes($f, $v.B)
        $got = try { $r = Get-FckPolEntries $f; "OK $($r[0].Data)" } catch { $_.Exception.Data['code'] }
    } finally { Remove-Item -LiteralPath $f }
    Assert-True ($got -eq $v.Want) "Registry.pol vector -> $($v.Want) (got $got)"
}
Assert-True ((Get-FckPolEntries 'C:\nonexistent\Registry.pol').Count -eq 0) 'Missing Registry.pol is empty'
$polDir = Join-Path ([IO.Path]::GetTempPath()) "fckpol-$PID"
[void][IO.Directory]::CreateDirectory("$polDir\Machine"); [void][IO.Directory]::CreateDirectory("$polDir\User")
try {
    [IO.File]::WriteAllBytes("$polDir\Machine\Registry.pol", $valid)
    $set = Get-FckPinnedSet $polDir
    Assert-True ($set.Count -eq 1 -and $set.Contains('HKLM:\SOFTWARE\POLICIES\T|v')) 'Pinned set maps Machine Registry.pol to HKLM'
} finally { Remove-Item -LiteralPath $polDir -Recurse -Force }
Write-Host "Pinned by local Group Policy: $(@($actions | Where-Object Pinned -eq 'Yes').Count) of $($actions.Count)"

. "$root\lib\WatchdogControl.ps1"; . "$root\lib\Guard.ps1"
$null = Test-FckJournalAcl  # must not throw on existing HKLM journal keys (Get-Acl -LiteralPath bug)
Assert-True ($null -eq (Test-FckGuardAcl "$env:ProgramFiles\Windows NT")) 'ACL check accepts a TrustedInstaller-owned folder'
Assert-True ($null -ne (Test-FckGuardAcl $root)) 'ACL check rejects a user-owned folder'

# CLI: invalid invocations must fail before any write.
$ErrorActionPreference = 'Continue'  # native stderr is expected here
$cases = @(
    @{ Args = @('-Audit','-Apply'); Code = 'INVALID_MODE' },
    @{ Args = @('-Apply'); Code = 'SELECTION_REQUIRED' },
    @{ Args = @('-Undo','-Module','Nope','-Action','x'); Code = 'UNKNOWN_MODULE' },
    @{ Args = @('-PauseWatchdog','-Module','Edge'); Code = 'INVALID_SELECTION' },
    @{ Args = @('-Apply','-Package','x','-Action','y'); Code = 'INVALID_PACKAGE_MODE' },
    @{ Args = @('-Apply','-Action','x','-Profile','Minimal'); Code = 'INVALID_PROFILE' },
    @{ Args = @('-Apply','-Profile','Custom','-DryRun'); Code = 'INVALID_PROFILE' },
    @{ Args = @('-Undo','-Profile','AuditOnly','-DryRun'); Code = 'SELECTION_REQUIRED' },
    @{ Args = @('-Adopt','-Profile','Minimal','-DryRun'); Code = 'INVALID_PROFILE' },
    @{ Args = @('-Apply','-Package','x','-Profile','Minimal','-DryRun'); Code = 'INVALID_PROFILE' },
    @{ Args = @('-Forget'); Code = 'SELECTION_REQUIRED' },
    @{ Args = @('-Forget','-Undo','-Action','x'); Code = 'INVALID_MODE' },
    @{ Args = @('-Guard','User','-Action','x'); Code = 'INVALID_SELECTION' },
    @{ Args = @('-Adopt','-Apply'); Code = 'INVALID_MODE' },
    @{ Args = @('-InstallGuard','-Module','Edge'); Code = 'INVALID_SELECTION' },
    @{ Args = @('-Guard','Machine'); Code = 'ADMIN_REQUIRED' }
)
if (Test-IsAdmin) { $cases = @($cases | Where-Object { $_.Code -ne 'ADMIN_REQUIRED' }) }  # elevated, it would run the real guard
foreach ($c in $cases) {
    $out = & powershell.exe -NoProfile -File "$root\fckwin.ps1" @($c.Args) 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 1 -and $out -match $c.Code) "CLI $($c.Args -join ' ') -> $($c.Code)"
}
& powershell.exe -NoProfile -File "$root\lib\Launcher.ps1" '--Bogus' 2>&1 | Out-Null
Assert-True ($LASTEXITCODE -eq 2) 'Launcher rejects unknown option'
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\lib\Launcher.ps1" '-Audit' '-Module' 'AI' 2>&1 | Out-String
Assert-True ($LASTEXITCODE -eq 0 -and $out -match '=== AI ===') 'Launcher accepts AI under tr-TR culture'
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\lib\Launcher.ps1" '-AUDIT' '--module' 'Edge' 2>&1 | Out-String
Assert-True ($LASTEXITCODE -eq 0 -and $out -match '=== Edge ===') 'Launcher options are case-insensitive under tr-TR'
# Batch acceptance: every case carries -DryRun, so nothing is written and no prompt is shown.
foreach ($c in @(@{ Verb = '-Apply'; Profile = 'minimal'; Token = 'Apply-Minimal' },
    @{ Verb = '-Undo'; Profile = 'Advanced'; Token = 'Undo-Advanced' })) {
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\fckwin.ps1" $c.Verb -Profile $c.Profile -Module AI -DryRun 2>&1 | Out-String
    Assert-True ($LASTEXITCODE -eq 0 -and $out -cmatch "$($c.Token) \| will change \d+" -and $out -cnotmatch "to confirm") "CLI batch preview $($c.Token)"
}
$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\lib\Launcher.ps1" '-Apply' '--profile' 'Balanced' '-Module' 'AI' '-DryRun' 2>&1 | Out-String
Assert-True ($LASTEXITCODE -eq 0 -and $out -cmatch 'Apply-Balanced \| will change') 'Launcher passes a batch preview'

# Menu tests: pure helpers (incl. tr-TR), static no-direct-write guard, redirected-stdin Audit fallback, quit smoke test.
. "$root\lib\Batch.ps1"; . "$root\lib\Menu.ps1"
Assert-True ((Resolve-FckMenuChoice '  i ' @('I','Q')) -ceq 'I') 'Menu choice normalizes i -> I under tr-TR'
Assert-True ((Resolve-FckMenuChoice 'a' @('A','Q')) -ceq 'A') 'Menu choice accepts lowercase ASCII'
Assert-True ((Resolve-FckMenuChoice '   ' @('A','Q')) -ceq '') 'Menu choice treats blank as empty'
Assert-True ($null -eq (Resolve-FckMenuChoice 'Z' @('A','Q'))) 'Menu choice rejects unknown key'
$fakeItems = @([pscustomobject]@{ Id='alpha_one'; Risk='Low' }, [pscustomobject]@{ Id='beta_two'; Risk='High' })
Assert-True ((Resolve-FckMenuItem '2' $fakeItems).Id -ceq 'beta_two') 'Menu item resolves 1-based row number'
Assert-True ((Resolve-FckMenuItem 'ALPHA_ONE' $fakeItems).Id -ceq 'alpha_one') 'Menu item resolves ordinal Id'
Assert-True ($null -eq (Resolve-FckMenuItem '3' $fakeItems)) 'Menu item rejects out-of-range index'
$fakePlan = @(
    [pscustomobject]@{ Item=$fakeItems[0]; State='Change' },
    [pscustomobject]@{ Item=$fakeItems[1]; State='Change' },
    [pscustomobject]@{ Item=$fakeItems[0]; State='Unchanged' },
    [pscustomobject]@{ Item=$fakeItems[1]; State='Kept' }
)
$sum = Get-FckMenuSummary $fakeItems $fakePlan
Assert-True ($sum.Total -eq 4 -and $sum.AtTarget -eq 1 -and $sum.PendingMin -eq 1 -and $sum.PendingBal -eq 1 -and $sum.PendingAdv -eq 2 -and $sum.Kept -eq 1) 'Menu summary counts match plan'
Assert-True (!(Select-String -Path "$root\lib\Menu.ps1" -Pattern 'Set-ItemProperty|Remove-ItemProperty|New-ItemProperty|sc\.exe|Register-ScheduledTask|Unregister-ScheduledTask|Remove-AppxPackage')) 'Menu has no direct write APIs'
$menuCalls = 0
Start-FckMenu (New-FckContext) @($actions | Where-Object Module -ceq 'AI') $null { param($p) $script:menuCalls++; 'Q' }
Assert-True ($menuCalls -eq 1) "Menu smoke test quits cleanly on Q (calls=$menuCalls)"
$out = '' | & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$root\fckwin.ps1" 2>&1 | Out-String
Assert-True ($LASTEXITCODE -eq 0 -and $out -cmatch '=== Maintenance ===' -and $out -cnotmatch 'FCKWIN Dashboard') 'Zero-arg redirected stdin falls back to Audit'

Write-Host "All tests passed ($($cases.Count) CLI cases)"
