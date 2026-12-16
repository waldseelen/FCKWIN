[CmdletBinding()]
param(
    [switch]$Audit, [switch]$DryRun, [switch]$Apply, [switch]$Undo,
    [switch]$PauseWatchdog, [switch]$RemoveWatchdog, [switch]$History, [switch]$Forget,
    [switch]$Menu, [string]$Module, [string]$Action, [string]$Package,
    [switch]$Adopt, [switch]$InstallGuard, [switch]$RemoveGuard,
    [ValidateSet('Machine','User')] [string]$Guard,
    [ValidateSet('Minimal','Balanced','Advanced','Custom','AuditOnly')]
    [string]$Profile = 'AuditOnly'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib\Transactions.ps1"
. "$PSScriptRoot\lib\Catalog.ps1"
. "$PSScriptRoot\lib\Plan.ps1"
. "$PSScriptRoot\lib\WatchdogControl.ps1"
. "$PSScriptRoot\lib\Guard.ps1"
. "$PSScriptRoot\lib\Batch.ps1"

function Confirm-FckChange($Expected) {
    if ((Read-Host "Type '$Expected' to confirm") -cne $Expected) { Stop-Fck CANCELLED 'No change requested.' }
}

function Show-FckInventory($Context, $Name) {
    switch ($Name) {
        'Watchdog' {
            Show-FckWatchdog (Get-FckWatchdog)
            if (Test-IsAdmin) { Get-FckGuardTasks | ForEach-Object { Write-Host "Watchdog v2 \FCKWIN\$($_.Name): $($_.State)" } }
            else { Write-Host 'Watchdog v2 tasks: run elevated to inspect.' }
        }
        'Appx' {
            Write-Host 'Eligible current-user packages | High | Removal has no Undo'
            Get-FckPackages $Context | ForEach-Object { Write-Host "  $_" }
        }
        'Maintenance' {
            Write-Host "Inventory only. User temp: $(Get-DirectorySizeMB $env:TEMP) MB (estimate). No cleanup."
        }
        'OneDrive' {
            foreach ($folder in 'Desktop','Personal','My Pictures') {
                $v = Read-FckValue @{Path=$script:UsfPath;Name=$folder}
                Write-Host "  $folder [$($v.Data)] | No migration or uninstall"
            }
        }
        'Edge' {
            Write-Host "Edge present=$(Test-Path -LiteralPath "$script:EdgeDir\Application\msedge.exe") | WebView2 version=$(Get-ActiveWebView2Version)"
            Write-Host 'Browser removal, ACL locks and updater changes are blocked.'
        }
        'Telemetry' { Write-Host 'Defender, firewall and hosts are excluded. Services: see svc_* actions.' }
    }
}

function Invoke-FckSelected($Context, $Item, [bool]$Reverse, [bool]$Preview, [bool]$Discard = $false) {
    if ($Discard) { Show-FckAction $Item -History; Write-Host "  $(Remove-FckJournal $Item -Preview)" }
    else { Show-FckAction $Item -Restore:$Reverse }
    if ($Preview) { return }
    if ($Item.NeedsAdmin -and !(Test-IsAdmin)) { Stop-Fck ADMIN_REQUIRED $Item.Id }
    if ($Reverse -and $Item.Pinned -ne 'No') {
        Write-Warning "$($Item.Id): local Group Policy (Registry.pol) may re-apply this value, so Undo may not last."
    }
    $before = Read-FckValue $Item
    Confirm-FckChange $Item.Id
    $lock = Enter-FckLock (Get-FckLockScope $Item)  # held across the write so the guard cannot interleave
    try {
        Assert-FckWatchdogIdle  # after the prompt: a trigger may have fired while waiting
        if (!(Test-FckEqual $before (Read-FckValue $Item))) { Stop-Fck CONFLICT $Item.Id }
        if ($Discard) { Write-Host (Remove-FckJournal $Item) }
        else { Write-Host (Invoke-FckTransaction $Item -Restore:$Reverse) }
    } finally { Exit-FckLock $lock }
}

# Adopt journals values already at target so the guard protects them. Values are not changed.
function Invoke-FckAdoptAll($Items, [bool]$Preview) {
    $ready = @()
    foreach ($item in $Items) {
        $scopeOk = !$item.NeedsAdmin -or (Test-IsAdmin)
        $state = if (!$scopeOk) { 'Skipped: needs elevation' }
                 else { try { Invoke-FckAdopt $item -Preview } catch { "Skipped: $($_.Exception.Message)" } }
        Write-Host "[$($item.Id)] $state"
        if ($state -like 'Would adopt*') { $ready += $item }
    }
    if ($Preview -or !$ready) { return }
    Confirm-FckChange 'Adopt'
    Assert-FckWatchdogIdle
    foreach ($item in $ready) {
        $lock = Enter-FckLock (Get-FckLockScope $item)
        try { Write-Host "[$($item.Id)] $(Invoke-FckAdopt $item)" } finally { Exit-FckLock $lock }
    }
}

function Start-Fck {
    if ([Environment]::Is64BitOperatingSystem -and ![Environment]::Is64BitProcess) {
        Stop-Fck WOW64_BLOCKED 'Run the 64-bit PowerShell; a 32-bit host sees a redirected registry.'
    }
    $modes = @($Audit,$Apply,$Undo,$PauseWatchdog,$RemoveWatchdog,$History,$Menu,$Forget,
        $Adopt,[bool]$Guard,$InstallGuard,$RemoveGuard | Where-Object { $_ })
    if ($modes.Count -gt 1 -or ($DryRun -and ($Audit -or $History -or $Menu))) {
        Stop-Fck INVALID_MODE 'Choose one operation. DryRun can modify Apply, Undo or a task operation.'
    }
    $control = $PauseWatchdog -or $RemoveWatchdog -or $InstallGuard -or $RemoveGuard
    if ($Guard -and ($DryRun -or $Module -or $Package -or $Action -or $Profile -ne 'AuditOnly')) {
        Stop-Fck INVALID_SELECTION 'Guard takes no other options.'
    }
    if (($control -or $Menu) -and ($Module -or $Package -or $Action -or $Profile -ne 'AuditOnly')) {
        Stop-Fck INVALID_SELECTION 'Task controls and Menu take no selectors.'
    }
    if ($Module -and $Module -notin $ModuleRegistry.Name) { Stop-Fck UNKNOWN_MODULE $Module }
    if ($Package -and ($Action -or $Undo -or $Forget -or $Adopt -or $History -or $Audit -or ($Module -and $Module -ne 'Appx') -or
        !($Apply -or $DryRun))) { Stop-Fck INVALID_PACKAGE_MODE $Package }
    if ($Forget -and !$Action) { Stop-Fck SELECTION_REQUIRED 'Forget needs one Action.' }
    # Canonical spelling for the confirmation token, which is compared case-sensitively.
    $batchProfile = 'Minimal','Balanced','Advanced' | Where-Object { [string]::Equals($_, $Profile, 'OrdinalIgnoreCase') }
    $batch = ($Apply -or $Undo) -and !$Action -and !$Package -and $batchProfile
    if (($Apply -or $Undo) -and !$Action -and !$Package -and !$batch -and $Profile -ne 'Custom') {
        Stop-Fck SELECTION_REQUIRED 'Choose one Action, Package or Profile.'
    }
    if ($Profile -ne 'AuditOnly' -and !$batch -and ($Apply -or $Undo -or $Forget -or $Adopt -or $Package -or $History)) {
        Stop-Fck INVALID_PROFILE 'Apply and Undo take Minimal, Balanced or Advanced alone; otherwise profiles only filter discovery.'
    }
    $write = ($Apply -or $Undo -or $Forget -or $Adopt -or $control) -and !$DryRun
    if ($write -and (Test-IsSystemAccount)) { Stop-Fck SYSTEM_BLOCKED 'Use an interactive account.' }
    if ($InstallGuard) { Install-FckGuard -Preview:$DryRun; return }
    if ($RemoveGuard) { Remove-FckGuard -Preview:$DryRun; return }
    if ($control) {
        $verb = if ($PauseWatchdog) { 'Pause' } else { 'Remove' }
        if ($DryRun) { Invoke-FckWatchdogControl $verb -Preview; return }
        $lock = Enter-FckLock 'Machine'
        try { Invoke-FckWatchdogControl $verb } finally { Exit-FckLock $lock }
        return
    }
    $ctx = New-FckContext
    if ($Guard) { Invoke-FckGuard $ctx $Guard; return }
    $banner = Join-Path $PSScriptRoot 'assets\fckwin-ascii.txt'
    if (($Menu -or $Audit -or !$modes.Count) -and (Test-Path -LiteralPath $banner)) {
        Write-Host (Get-Content -LiteralPath $banner -Raw) -ForegroundColor Red
    }
    if ($Package) {
        if (!$write) { Invoke-FckPackage $ctx $Package; return }
        Assert-FckWatchdogIdle
        $lock = Enter-FckLock 'User'
        try { Invoke-FckPackage $ctx $Package -Execute } finally { Exit-FckLock $lock }
        return
    }
    $items = @(Get-FckActions $ctx | Where-Object {
        (!$Module -or $_.Module -eq $Module) -and (!$Action -or $_.Id -eq $Action) -and
        ($Profile -ne 'Minimal' -or $_.Risk -eq 'Low') -and
        ($Profile -ne 'Balanced' -or $_.Risk -ne 'High')
    })
    if ($Action -and $items.Count -ne 1) { Stop-Fck UNKNOWN_ACTION $Action }
    if ($Menu) {
        $items | Format-Table Id,Module,Risk,Impact -Wrap | Out-Host
        $choice = Read-Host 'Action ID (empty to quit)'
        if (!$choice) { return }
        $selected = @($items | Where-Object Id -eq $choice)
        if ($selected.Count -ne 1) { Stop-Fck UNKNOWN_ACTION $choice }
        $command = Read-Host 'Preview [default], Apply or Undo'
        if ($command -notin 'Apply','Undo') { Show-FckAction $selected[0]; return }
        if (Test-IsSystemAccount) { Stop-Fck SYSTEM_BLOCKED $choice }
        Invoke-FckSelected $ctx $selected[0] ($command -eq 'Undo') $false
        return
    }
    if ($batch) {
        $verb = if ($Undo) { 'Undo' } else { 'Apply' }
        Invoke-FckBatch $items ([bool]$Undo) ([bool]$DryRun) "$verb-$batchProfile"; return
    }
    if ($Adopt) { Invoke-FckAdoptAll $items ([bool]$DryRun); return }
    if ($Apply -or $Undo -or $Forget) {
        Invoke-FckSelected $ctx $items[0] ([bool]$Undo) ([bool]$DryRun) ([bool]$Forget); return
    }
    $failures = 0
    foreach ($m in $ModuleRegistry) {
        if ($Module -and $Module -ne $m.Name) { continue }
        if (!$History -and !$Action) {
            Write-Host "=== $($m.Name) ==="
            try { Show-FckInventory $ctx $m.Name }
            catch { Write-Warning $_.Exception.Message; $failures++ }
        }
        foreach ($item in $items) {
            if ($item.Module -ne $m.Name) { continue }
            try { Show-FckAction $item -History:$History }
            catch { Write-Warning $_.Exception.Message; $failures++ }
        }
    }
    if ($failures) { Stop-Fck INCOMPLETE "$failures checks failed." }
}

try { Start-Fck }
catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    if ($script:GuardStarted) {
        try { Write-FckGuardLog $Guard "ERROR $($_.Exception.Message)" }
        catch { [Console]::Error.WriteLine("Guard log unavailable: $($_.Exception.Message)") }
    }
    exit 1
}
exit 0
