# Read-only interactive v2 dashboard. Every write delegates to existing v2 transaction/guard functions.

$script:Rule = '-' * 68

function Resolve-FckMenuChoice($Raw, [string[]]$AllowedKeys) {
    if ($null -eq $Raw) { return '' }
    $norm = ([string]$Raw).Trim().ToUpperInvariant()
    if (!$norm) { return '' }
    if ($AllowedKeys -ccontains $norm) { return $norm }
    return $null
}

function Resolve-FckMenuItem($Raw, $List) {
    if ($null -eq $Raw -or !$List) { return $null }
    $trimmed = ([string]$Raw).Trim()
    if (!$trimmed) { return $null }
    if ($trimmed -cmatch '^[0-9]+$') {
        $idx = 0
        if ([int]::TryParse($trimmed, [ref]$idx) -and $idx -ge 1 -and $idx -le $List.Count) { return $List[$idx - 1] }
        return $null
    }
    foreach ($item in $List) { if ([string]::Equals($item.Id, $trimmed, 'OrdinalIgnoreCase')) { return $item } }
    return $null
}

function Format-FckShortText([string]$Text, [int]$Max) {
    if ($Text.Length -le $Max) { return $Text }
    return $Text.Substring(0, $Max - 3) + '...'
}

function Get-FckMenuSummary($Items, $Plan = $null) {
    $rows = if ($null -ne $Plan) { @($Plan) } else { @(Get-FckBatchPlan $Items $false) }
    $pending = @($rows | Where-Object { $_.State -ceq 'Change' })
    [pscustomobject]@{
        Total      = $rows.Count
        AtTarget   = @($rows | Where-Object { $_.State -ceq 'Unchanged' }).Count
        PendingMin = @($pending | Where-Object { $_.Item.Risk -ceq 'Low' }).Count
        PendingBal = @($pending | Where-Object { $_.Item.Risk -cne 'High' }).Count
        PendingAdv = $pending.Count
        Kept       = @($rows | Where-Object { $_.State -ceq 'Kept' }).Count
        NeedsAdmin = @($rows | Where-Object { $_.State -ceq 'NeedsAdmin' }).Count
        Conflict   = @($rows | Where-Object { $_.State -ceq 'Conflict' }).Count
        Error      = @($rows | Where-Object { $_.State -ceq 'Error' }).Count
    }
}

function Get-FckMenuPlan($Items) {
    Write-Host "  Scanning $($Items.Count) actions..." -ForegroundColor DarkGray
    return @(Get-FckBatchPlan $Items $false)
}

function Invoke-FckMenuSafe([scriptblock]$Body) {
    try { & $Body } catch { Write-Host "  [!] $($_.Exception.Message)" -ForegroundColor Red }
}

function Wait-FckMenuPause([scriptblock]$ReadLine) {
    [void](& $ReadLine '  Press Enter to continue')
}

function Write-FckMenuKV([string]$Label, [string]$Value, [string]$Color = 'White', [string]$Hint = '') {
    Write-Host ("  {0,-11}" -f $Label) -NoNewline -ForegroundColor DarkGray
    Write-Host $Value -NoNewline -ForegroundColor $Color
    if ($Hint) { Write-Host "  $Hint" -ForegroundColor DarkGray } else { Write-Host '' }
}

function Write-FckMenuKey([string]$Key, [string]$Title, [string]$Desc = '') {
    Write-Host "  [$Key] " -NoNewline -ForegroundColor Red
    if ($Desc) {
        Write-Host ("{0,-20}" -f $Title) -NoNewline -ForegroundColor White
        Write-Host $Desc -ForegroundColor DarkGray
    } else { Write-Host $Title -ForegroundColor White }
}

function Get-FckStateColor([string]$State) {
    switch -CaseSensitive ($State) {
        'Unchanged'  { 'Green' }
        'Change'     { 'Yellow' }
        'Kept'       { 'Cyan' }
        'NeedsAdmin' { 'DarkYellow' }
        'Pinned'     { 'Magenta' }
        'Conflict'   { 'Red' }
        'Error'      { 'Red' }
        default      { 'Gray' }
    }
}

function Show-FckMenuHeader($Summary) {
    $isAdmin = Test-IsAdmin
    Write-Host ''
    Write-Host $script:Rule -ForegroundColor DarkGray
    Write-FckMenuKV 'SYSTEM' "Windows $([Environment]::OSVersion.Version)" 'White'
    if ($isAdmin) { Write-FckMenuKV 'TOKEN' 'Admin' 'Green' '(full access)' }
    else { Write-FckMenuKV 'TOKEN' 'Standard' 'Yellow' '(Run as admin for HKLM & Guard)' }
    if ($isAdmin) {
        try {
            $tasks = @(Get-FckGuardTasks | ForEach-Object { "$($_.Name):$($_.State)" })
            Write-FckMenuKV 'GUARD v2' ($tasks -join '  |  ') $(if ($tasks.Count -eq 2) { 'Green' } else { 'Yellow' })
        } catch { Write-FckMenuKV 'GUARD v2' 'unavailable' 'Red' "($($_.Exception.Message))" }
    } else {
        Write-FckMenuKV 'GUARD v2' 'run elevated to inspect' 'DarkYellow'
    }
    try {
        $wd = Get-FckWatchdog
        if (!$wd) { Write-FckMenuKV 'LEGACY' 'absent' 'Green' }
        elseif ($wd.Denied) { Write-FckMenuKV 'LEGACY' 'unknown' 'DarkYellow' '(run elevated)' }
        elseif ($wd.Enabled) { Write-FckMenuKV 'LEGACY' 'ACTIVE' 'Red' '(pause before writes)' }
        else { Write-FckMenuKV 'LEGACY' 'disabled' 'Green' }
    } catch { Write-FckMenuKV 'LEGACY' 'unavailable' 'Red' "($($_.Exception.Message))" }
    Write-FckMenuKV 'PROTECTED' 'Defender, UAC, Firewall, BitLocker, WU' 'DarkGray'
    Write-Host $script:Rule -ForegroundColor DarkGray
    Write-Host '  ACTIONS    ' -NoNewline -ForegroundColor DarkGray
    Write-Host "$($Summary.Total)" -NoNewline -ForegroundColor White
    Write-Host ' total  |  ' -NoNewline -ForegroundColor DarkGray
    Write-Host "$($Summary.AtTarget)" -NoNewline -ForegroundColor Green
    Write-Host ' at target  |  ' -NoNewline -ForegroundColor DarkGray
    Write-Host "$($Summary.PendingMin)/$($Summary.PendingBal)/$($Summary.PendingAdv)" -NoNewline -ForegroundColor $(if ($Summary.PendingAdv -gt 0) { 'Yellow' } else { 'Green' })
    Write-Host ' pending (M/B/A)' -ForegroundColor DarkGray
    Write-Host '  FLAGS      ' -NoNewline -ForegroundColor DarkGray
    Write-Host "$($Summary.Kept)" -NoNewline -ForegroundColor $(if ($Summary.Kept -gt 0) { 'Cyan' } else { 'Gray' })
    Write-Host ' kept     |  ' -NoNewline -ForegroundColor DarkGray
    Write-Host "$($Summary.NeedsAdmin)" -NoNewline -ForegroundColor $(if ($Summary.NeedsAdmin -gt 0) { 'DarkYellow' } else { 'Gray' })
    Write-Host ' admin        |  ' -NoNewline -ForegroundColor DarkGray
    Write-Host "$($Summary.Conflict)" -NoNewline -ForegroundColor $(if ($Summary.Conflict -gt 0) { 'Red' } else { 'Gray' })
    Write-Host ' conflict  |  ' -NoNewline -ForegroundColor DarkGray
    Write-Host "$($Summary.Error)" -NoNewline -ForegroundColor $(if ($Summary.Error -gt 0) { 'Red' } else { 'Gray' })
    Write-Host ' err' -ForegroundColor DarkGray
    Write-Host $script:Rule -ForegroundColor DarkGray
}

function Invoke-FckMenuBatch($Items, [string]$ModuleName, [scriptblock]$ReadLine) {
    $scope = if ($ModuleName) { " :: $ModuleName" } else { '' }
    Write-Host ''
    Write-Host "  PROFILE BATCH$scope" -ForegroundColor Red
    Write-Host $script:Rule -ForegroundColor DarkGray
    Write-FckMenuKey '1' 'Minimal' 'Low risk only'
    Write-FckMenuKey '2' 'Balanced' 'Low + Medium risk'
    Write-FckMenuKey '3' 'Advanced' 'All risks'
    Write-FckMenuKey 'B' 'Back'
    $pChoice = Resolve-FckMenuChoice (& $ReadLine '  Profile') @('1','2','3','B')
    if (!$pChoice -or $pChoice -ceq 'B') { return $false }
    $profileName = switch -CaseSensitive ($pChoice) { '1' { 'Minimal' } '2' { 'Balanced' } '3' { 'Advanced' } }
    Write-Host ''
    Write-Host "  $profileName" -ForegroundColor White
    Write-FckMenuKey 'P' 'Preview Apply'
    Write-FckMenuKey 'R' 'Preview Undo'
    Write-FckMenuKey 'A' 'Apply' 'Requires typed confirmation'
    Write-FckMenuKey 'U' 'Undo' 'Requires typed confirmation'
    Write-FckMenuKey 'B' 'Back'
    $vChoice = Resolve-FckMenuChoice (& $ReadLine '  Operation') @('P','R','A','U','B')
    if (!$vChoice -or $vChoice -ceq 'B') { return $false }
    $subset = @($Items | Where-Object {
        (!$ModuleName -or $_.Module -ceq $ModuleName) -and
        ($profileName -cne 'Minimal' -or $_.Risk -ceq 'Low') -and
        ($profileName -cne 'Balanced' -or $_.Risk -cne 'High')
    })
    $reverse = $vChoice -cin 'R','U'
    $preview = $vChoice -cin 'P','R'
    if (!$preview -and (Test-IsSystemAccount)) { Write-Host '  [!] SYSTEM_BLOCKED - Use an interactive account.' -ForegroundColor Red; return $false }
    $verb = if ($reverse) { 'Undo' } else { 'Apply' }
    Invoke-FckMenuSafe { Invoke-FckBatch $subset $reverse $preview "$verb-$profileName" }
    Wait-FckMenuPause $ReadLine
    return (!$preview)
}

function Invoke-FckMenuAction($Context, $Item, [scriptblock]$ReadLine) {
    Write-Host ''
    Write-Host $script:Rule -ForegroundColor DarkGray
    Invoke-FckMenuSafe { Show-FckAction $Item }
    if ($Item.Pinned -ceq 'Yes') {
        Write-Host '  [GP] Pinned by local Group Policy: Undo may not last.' -ForegroundColor Magenta
    } elseif ($Item.Pinned -ceq 'Unknown') {
        Write-Host '  [GP?] Registry.pol unreadable: pin state unknown.' -ForegroundColor Red
    }
    Write-Host $script:Rule -ForegroundColor DarkGray
    Write-FckMenuKey 'A' 'Apply' 'Requires typed confirmation'
    Write-FckMenuKey 'U' 'Undo' 'Requires typed confirmation'
    Write-FckMenuKey 'F' 'Forget' 'Preview & drop journal record only'
    Write-FckMenuKey 'B' 'Back'
    $cmd = Resolve-FckMenuChoice (& $ReadLine '  Action') @('A','U','F','B')
    if (!$cmd -or $cmd -ceq 'B') { return $false }
    if (Test-IsSystemAccount) { Write-Host '  [!] SYSTEM_BLOCKED - Use an interactive account.' -ForegroundColor Red; return $false }
    if ($cmd -ceq 'F') { Invoke-FckMenuSafe { Write-Host "  Preview: $(Remove-FckJournal $Item -Preview)" -ForegroundColor DarkYellow } }
    Invoke-FckMenuSafe {
        switch -CaseSensitive ($cmd) {
            'A' { Invoke-FckSelected $Context $Item $false $false }
            'U' { Invoke-FckSelected $Context $Item $true $false }
            'F' { Invoke-FckSelected $Context $Item $false $false $true }
        }
    }
    Wait-FckMenuPause $ReadLine
    return $true
}

function Start-FckMenuModules($Context, $Items, $Plan, [scriptblock]$ReadLine) {
    $dirty = $false
    while ($true) {
        Write-Host ''
        Write-Host '  MODULES' -ForegroundColor Red
        Write-Host $script:Rule -ForegroundColor DarkGray
        $mods = @($ModuleRegistry)
        for ($i = 0; $i -lt $mods.Count; $i++) {
            $name = $mods[$i].Name
            $mRows = @($Plan | Where-Object { $_.Item.Module -ceq $name })
            $mPending = @($mRows | Where-Object { $_.State -ceq 'Change' }).Count
            Write-Host ("  [{0,2}] " -f ($i + 1)) -NoNewline -ForegroundColor Red
            Write-Host ("{0,-19}" -f $name) -NoNewline -ForegroundColor White
            Write-Host ("{0,3} actions   " -f $mRows.Count) -NoNewline -ForegroundColor DarkGray
            Write-Host ("{0,2} pending" -f $mPending) -ForegroundColor $(if ($mPending -gt 0) { 'Yellow' } else { 'Green' })
        }
        Write-Host $script:Rule -ForegroundColor DarkGray
        $raw = & $ReadLine '  Module # (Enter/B back)'
        $trimmed = if ($null -eq $raw) { '' } else { ([string]$raw).Trim() }
        if (!$trimmed -or $trimmed.ToUpperInvariant() -ceq 'B') { return $dirty }
        $idx = 0
        if (![int]::TryParse($trimmed, [ref]$idx) -or $idx -lt 1 -or $idx -gt $mods.Count) {
            Write-Host "  [!] Unknown module: $trimmed" -ForegroundColor Yellow; continue
        }
        $modName = $mods[$idx - 1].Name
        $mItems = @($Items | Where-Object { $_.Module -ceq $modName })
        $mPlan = @($Plan | Where-Object { $_.Item.Module -ceq $modName })
        Write-Host ''
        Write-Host "  $modName" -ForegroundColor Red
        Write-Host $script:Rule -ForegroundColor DarkGray
        if ($modName -ceq 'Appx') {
            Write-Host '  AppX removal is CLI-only (irreversible, no Undo):' -ForegroundColor DarkYellow
            Invoke-FckMenuSafe {
                $pkgs = @(Get-FckPackages $Context)
                if (!$pkgs.Count) { Write-Host '  No eligible packages found.' -ForegroundColor DarkGray }
                foreach ($p in $pkgs) { Write-Host "  $p" -ForegroundColor Gray; Write-Host "    .\fckwin.bat -Apply -Package $p -DryRun" -ForegroundColor DarkGray }
            }
        }
        if (!$mPlan.Count) { Wait-FckMenuPause $ReadLine; continue }
        for ($j = 0; $j -lt $mPlan.Count; $j++) {
            $row = $mPlan[$j]
            $riskColor = if ($row.Item.Risk -ceq 'High') { 'Red' } elseif ($row.Item.Risk -ceq 'Medium') { 'Yellow' } else { 'Green' }
            $pinBadge = if ($row.Item.Pinned -ceq 'Yes') { ' [GP]' } elseif ($row.Item.Pinned -ceq 'Unknown') { ' [GP?]' } else { '' }
            Write-Host ("  [{0,2}] " -f ($j + 1)) -NoNewline -ForegroundColor Red
            Write-Host ("{0,-32} " -f (Format-FckShortText $row.Item.Id 32)) -NoNewline -ForegroundColor White
            Write-Host ("{0,-6} " -f $row.Item.Risk) -NoNewline -ForegroundColor $riskColor
            Write-Host ("{0,-10}" -f $row.State) -NoNewline -ForegroundColor (Get-FckStateColor $row.State)
            if ($pinBadge) { Write-Host $pinBadge -ForegroundColor $(if ($pinBadge -ceq ' [GP]') { 'Magenta' } else { 'Red' }) } else { Write-Host '' }
            Write-Host "       $(Format-FckShortText $row.Item.Impact 60)" -ForegroundColor DarkGray
        }
        Write-Host $script:Rule -ForegroundColor DarkGray
        $pick = & $ReadLine '  Row # / ID / [M] Batch / [B] Back'
        $pTrim = if ($null -eq $pick) { '' } else { ([string]$pick).Trim() }
        if (!$pTrim -or $pTrim.ToUpperInvariant() -ceq 'B') { continue }
        if ($pTrim.ToUpperInvariant() -ceq 'M') {
            if (Invoke-FckMenuBatch $Items $modName $ReadLine) { $dirty = $true; $Plan = Get-FckMenuPlan $Items }
            continue
        }
        $selected = Resolve-FckMenuItem $pTrim $mItems
        if (!$selected) { Write-Host "  [!] Unknown action: $pTrim" -ForegroundColor Yellow; continue }
        if (Invoke-FckMenuAction $Context $selected $ReadLine) { $dirty = $true; $Plan = Get-FckMenuPlan $Items }
    }
}

function Invoke-FckMenuHistory($Context, $Items, [scriptblock]$ReadLine) {
    $records = @()
    foreach ($item in $Items) {
        $st = $null
        try { $rec = Read-FckJournal $item; if ($rec) { $st = [string]$rec.Status } }
        catch { if ($_.Exception.Data['code'] -ceq 'BAD_JOURNAL') { $st = 'BAD_JOURNAL' } }
        if ($st) { $records += [pscustomobject]@{ Item=$item; Status=$st } }
    }
    $applied = @($records | Where-Object { $_.Status -ceq 'Applied' }).Count
    $restored = @($records | Where-Object { $_.Status -ceq 'Restored' }).Count
    $other = $records.Count - $applied - $restored
    Write-Host ''
    Write-Host "  HISTORY ($($records.Count) total | Applied: $applied | Restored: $restored | Attention: $other)" -ForegroundColor Red
    Write-Host $script:Rule -ForegroundColor DarkGray
    if (!$records.Count) { Write-Host '  No backed-up actions found.' -ForegroundColor DarkGray; Wait-FckMenuPause $ReadLine; return $false }
    Write-FckMenuKey '1' 'All' "$($records.Count) records"
    Write-FckMenuKey '2' 'Applied' "$applied active"
    Write-FckMenuKey '3' 'Restored' "$restored undone"
    Write-FckMenuKey '4' 'Attention' "$other pending/bad"
    Write-FckMenuKey 'B' 'Back'
    $fChoice = Resolve-FckMenuChoice (& $ReadLine '  Filter') @('1','2','3','4','B')
    if (!$fChoice -or $fChoice -ceq 'B') { return $false }
    $view = switch -CaseSensitive ($fChoice) {
        '1' { $records }
        '2' { @($records | Where-Object { $_.Status -ceq 'Applied' }) }
        '3' { @($records | Where-Object { $_.Status -ceq 'Restored' }) }
        '4' { @($records | Where-Object { $_.Status -cnotin 'Applied','Restored' }) }
    }
    if (!$view.Count) { Write-Host '  No matching records.' -ForegroundColor DarkGray; Wait-FckMenuPause $ReadLine; return $false }
    $page = 0; $pageSize = 20; $pages = [int][Math]::Ceiling($view.Count / $pageSize)
    $viewItems = @($view | ForEach-Object { $_.Item })
    while ($true) {
        $start = $page * $pageSize; $end = [Math]::Min($start + $pageSize, $view.Count)
        Write-Host ''
        Write-Host "  HISTORY  page $($page + 1)/$pages  ($($start + 1)-$end of $($view.Count))" -ForegroundColor Red
        Write-Host $script:Rule -ForegroundColor DarkGray
        for ($i = $start; $i -lt $end; $i++) {
            $r = $view[$i]
            $c = if ($r.Status -ceq 'Applied') { 'Green' } elseif ($r.Status -ceq 'Restored') { 'Cyan' } else { 'Red' }
            Write-Host ("  [{0,3}] " -f ($i + 1)) -NoNewline -ForegroundColor Red
            Write-Host ("{0,-32} " -f (Format-FckShortText $r.Item.Id 32)) -NoNewline -ForegroundColor White
            Write-Host ("{0,-11} " -f $r.Status) -NoNewline -ForegroundColor $c
            Write-Host $r.Item.Module -ForegroundColor DarkGray
        }
        Write-Host $script:Rule -ForegroundColor DarkGray
        $raw = & $ReadLine '  Row # / ID / [N] Next / [P] Prev / [B] Back'
        $t = if ($null -eq $raw) { '' } else { ([string]$raw).Trim() }
        $u = $t.ToUpperInvariant()
        if (!$t -or $u -ceq 'B') { return $false }
        if ($u -ceq 'N') { if ($page + 1 -lt $pages) { $page++ }; continue }
        if ($u -ceq 'P') { if ($page -gt 0) { $page-- }; continue }
        $selected = Resolve-FckMenuItem $t $viewItems
        if (!$selected) { Write-Host "  [!] Unknown record: $t" -ForegroundColor Yellow; continue }
        return (Invoke-FckMenuAction $Context $selected $ReadLine)
    }
}

function Invoke-FckMenuGuard([scriptblock]$ReadLine) {
    Write-Host ''
    Write-Host '  GUARD / WATCHDOG' -ForegroundColor Red
    Write-Host $script:Rule -ForegroundColor DarkGray
    Invoke-FckMenuSafe {
        Show-FckWatchdog (Get-FckWatchdog)
        if (Test-IsAdmin) { Get-FckGuardTasks | ForEach-Object { Write-Host "  Guard v2 \FCKWIN\$($_.Name): $($_.State)" -ForegroundColor White } }
        else { Write-Host '  Guard v2: run elevated to inspect or modify.' -ForegroundColor DarkYellow }
    }
    Write-Host $script:Rule -ForegroundColor DarkGray
    Write-FckMenuKey '1' 'InstallGuard' 'Copy to Program Files + register tasks'
    Write-FckMenuKey '2' 'RemoveGuard' 'Unregister tasks (journal stays)'
    Write-FckMenuKey '3' 'Pause Legacy' 'Disable v1 SelfHeal task'
    Write-FckMenuKey '4' 'Remove Legacy' 'Delete v1 SelfHeal task'
    Write-FckMenuKey 'B' 'Back'
    $cmd = Resolve-FckMenuChoice (& $ReadLine '  Guard') @('1','2','3','4','B')
    if (!$cmd -or $cmd -ceq 'B') { return $false }
    if (Test-IsSystemAccount) { Write-Host '  [!] SYSTEM_BLOCKED - Use an interactive account.' -ForegroundColor Red; return $false }
    Invoke-FckMenuSafe {
        switch -CaseSensitive ($cmd) {
            '1' { Install-FckGuard }
            '2' { Remove-FckGuard }
            '3' { $lock = Enter-FckLock 'Machine'; try { Invoke-FckWatchdogControl 'Pause' } finally { Exit-FckLock $lock } }
            '4' { $lock = Enter-FckLock 'Machine'; try { Invoke-FckWatchdogControl 'Remove' } finally { Exit-FckLock $lock } }
        }
    }
    Wait-FckMenuPause $ReadLine
    return $true
}

function Start-FckMenu($Context, $Items, [scriptblock]$ShowAudit = $null, [scriptblock]$ReadLine = { param($p) Read-Host $p }) {
    $plan = Get-FckMenuPlan $Items
    while ($true) {
        Show-FckMenuHeader (Get-FckMenuSummary $Items $plan)
        Write-FckMenuKey '1' 'Profile Batch' 'Apply / Undo / Preview by risk'
        Write-FckMenuKey '2' 'Browse Modules' 'Pick a module & single action'
        Write-FckMenuKey '3' 'History' 'Filter & manage backed-up records'
        Write-FckMenuKey '4' 'Adopt' 'Guard values already at target'
        Write-FckMenuKey '5' 'Guard / Watchdog' 'Inspect or control watchdog'
        Write-FckMenuKey 'A' 'Full Audit' 'Print full read-only report'
        Write-FckMenuKey 'Q' 'Quit' 'Exit (no changes written)'
        Write-Host $script:Rule -ForegroundColor DarkGray
        $raw = & $ReadLine '  fckwin'
        $choice = Resolve-FckMenuChoice $raw @('1','2','3','4','5','A','Q')
        if ($null -eq $choice) { Write-Host "  [!] Unknown option: $raw" -ForegroundColor Yellow; continue }
        if ($choice -ceq '' -or $choice -ceq 'Q') { return }
        $changed = switch -CaseSensitive ($choice) {
            '1' { Invoke-FckMenuBatch $Items '' $ReadLine }
            '2' { Start-FckMenuModules $Context $Items $plan $ReadLine }
            '3' { Invoke-FckMenuHistory $Context $Items $ReadLine }
            '4' {
                Invoke-FckMenuSafe { Invoke-FckAdoptAll $Items $true }
                $go = Resolve-FckMenuChoice (& $ReadLine '  Proceed to Adopt? [Y/N]') @('Y','N')
                if ($go -ceq 'Y') {
                    if (Test-IsSystemAccount) { Write-Host '  [!] SYSTEM_BLOCKED - Use an interactive account.' -ForegroundColor Red; $false }
                    else { Invoke-FckMenuSafe { Invoke-FckAdoptAll $Items $false }; Wait-FckMenuPause $ReadLine; $true }
                } else { $false }
            }
            '5' { Invoke-FckMenuGuard $ReadLine }
            'A' { if ($ShowAudit) { Invoke-FckMenuSafe $ShowAudit; Wait-FckMenuPause $ReadLine }; $false }
        }
        if ($changed) { $plan = Get-FckMenuPlan $Items }
    }
}
