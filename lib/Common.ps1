# FCKWIN Core Library: Common utilities, logging, mutex, and PS 5.1-safe helpers

Set-StrictMode -Version Latest

function Write-FckLog {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO', 'DRIFT', 'APPLY', 'DRYRUN', 'UNDO', 'WARN', 'ERROR')][string]$Level = 'INFO',
        [string]$LogFile,
        [switch]$Silent
    )
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $line = "[$ts] [$Level] $Message"
    if ($LogFile) {
        $dir = Split-Path -Parent $LogFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        [System.IO.File]::AppendAllText($LogFile, ($line + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))
    }
    if (-not $Silent) {
        $color = switch ($Level) {
            'DRIFT'  { 'Yellow' }
            'APPLY'  { 'Green' }
            'DRYRUN' { 'Cyan' }
            'UNDO'   { 'Magenta' }
            'WARN'   { 'DarkYellow' }
            'ERROR'  { 'Red' }
            default  { 'Gray' }
        }
        Write-Host $line -ForegroundColor $color
    }
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

function Read-JsonFile {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Required config file not found: $Path"
    }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    return ($raw | ConvertFrom-Json)
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-FckOsInfo {
    $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $build = 0
    if ($cv -and $cv.CurrentBuildNumber) {
        [int]::TryParse([string]$cv.CurrentBuildNumber, [ref]$build) | Out-Null
    }
    $disp = if ($cv -and $cv.DisplayVersion) { [string]$cv.DisplayVersion } else { 'Unknown' }
    $prod = if ($build -ge 22000) { 'Windows 11' } else { 'Windows 10' }
    $hasGpedit = Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\gpedit.msc')
    return [PSCustomObject]@{
        ProductName    = $prod
        BuildNumber    = $build
        DisplayVersion = $disp
        HasGpedit      = $hasGpedit
    }
}

function Enter-FckMutex {
    param([string]$Name = 'Global\FCKWIN_Engine_Lock')
    $createdNew = $false
    $mutex = New-Object System.Threading.Mutex($false, $Name, [ref]$createdNew)
    $acquired = $false
    try {
        $acquired = $mutex.WaitOne(5000)
    } catch [System.Threading.AbandonedMutexException] {
        $acquired = $true
    }
    if (-not $acquired) {
        $mutex.Dispose()
        throw "Another FCKWIN instance is already running (mutex: $Name)."
    }
    return $mutex
}

function Exit-FckMutex {
    param($Mutex)
    if ($null -ne $Mutex) {
        try { $Mutex.ReleaseMutex() } catch {}
        try { $Mutex.Dispose() } catch {}
    }
}

function Test-IsSystemAccount {
    return ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -eq 'S-1-5-18')
}

function Resolve-FckRegistryPaths {
    param([Parameter(Mandatory)][string]$Path)
    if ($Path -notlike 'HKCU:\*' -or -not (Test-IsSystemAccount)) {
        return @($Path)
    }
    # When Watchdog runs as SYSTEM, mirror HKCU:\ writes to all loaded real user hives (S-1-5-21-*)
    $sub = $Path.Substring(6)
    $sids = @(Get-ChildItem -LiteralPath 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -match '^S-1-5-21-\d+-\d+-\d+-\d+$' } |
        Select-Object -ExpandProperty PSChildName)
    if ($sids.Count -eq 0) { return @($Path) }
    $resolved = @()
    foreach ($sid in $sids) {
        $resolved += "Registry::HKEY_USERS\$sid\$sub"
    }
    return $resolved
}

function Get-RegistryValueSafe {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name
    )
    $targets = Resolve-FckRegistryPaths -Path $Path
    $first = $targets[0]
    if (-not (Test-Path -LiteralPath $first)) {
        return [PSCustomObject]@{ Exists = $false; Value = $null }
    }
    try {
        $item = Get-ItemProperty -LiteralPath $first -Name $Name -ErrorAction Stop
        return [PSCustomObject]@{ Exists = $true; Value = $item.$Name }
    } catch {
        return [PSCustomObject]@{ Exists = $false; Value = $null }
    }
}

function Set-RegistryValueSafe {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('DWord', 'String', 'ExpandString', 'QWord', 'Binary')][string]$Type,
        [Parameter(Mandatory)]$Value,
        [switch]$DryRun,
        [string]$LogFile,
        [switch]$Silent
    )
    foreach ($target in (Resolve-FckRegistryPaths -Path $Path)) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "SET REG $target -> $Name ($Type) = $Value" -LogFile $LogFile -Silent:$Silent
            continue
        }
        if (-not (Test-Path -LiteralPath $target)) {
            New-Item -Path $target -Force | Out-Null
        }
        New-ItemProperty -LiteralPath $target -Name $Name -PropertyType $Type -Value $Value -Force | Out-Null
    }
}

function Remove-RegistryValueSafe {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Name,
        [switch]$DryRun,
        [string]$LogFile,
        [switch]$Silent
    )
    $removed = $false
    foreach ($target in (Resolve-FckRegistryPaths -Path $Path)) {
        if (-not (Test-Path -LiteralPath $target)) { continue }
        $exists = $false
        try { Get-ItemProperty -LiteralPath $target -Name $Name -ErrorAction Stop | Out-Null; $exists = $true } catch {}
        if (-not $exists) { continue }
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "DEL REG $target -> $Name" -LogFile $LogFile -Silent:$Silent
            $removed = $true
            continue
        }
        Remove-ItemProperty -LiteralPath $target -Name $Name -Force -ErrorAction SilentlyContinue
        $removed = $true
    }
    return $removed
}

function Get-ServiceStartModeSafe {
    param([Parameter(Mandatory)][string]$Name)
    $svc = Get-CimInstance -ClassName Win32_Service -Filter "Name='$Name'" -ErrorAction SilentlyContinue
    if (-not $svc) { return $null }
    switch ($svc.StartMode) {
        'Auto'     { return 'Automatic' }
        'Manual'   { return 'Manual' }
        'Disabled' { return 'Disabled' }
        default    { return [string]$svc.StartMode }
    }
}

function Set-ServiceStartModeSafe {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('Automatic', 'Manual', 'Disabled')][string]$StartType,
        [switch]$StopIfDisabling,
        [switch]$DryRun,
        [string]$LogFile,
        [switch]$Silent
    )
    $current = Get-ServiceStartModeSafe -Name $Name
    if ($null -eq $current) { return $false }
    if ($current -eq $StartType) { return $false }
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "SET SERVICE $Name : $current -> $StartType" -LogFile $LogFile -Silent:$Silent
        return $true
    }
    if ($StopIfDisabling -and $StartType -eq 'Disabled') {
        Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
    }
    $scMode = switch ($StartType) {
        'Automatic' { 'auto' }
        'Manual'    { 'demand' }
        'Disabled'  { 'disabled' }
    }
    & sc.exe config $Name start= $scMode | Out-Null
    return $true
}

function New-FckAuditResult {
    param([string]$Module, [string[]]$Items)
    $list = @()
    if ($Items) { $list = @($Items) }
    return [PSCustomObject]@{
        Module     = $Module
        DriftCount = $list.Count
        Items      = $list
    }
}

function New-FckActionResult {
    param([string]$Module, [int]$Applied = 0, [int]$Skipped = 0, [string[]]$Errors = @())
    return [PSCustomObject]@{
        Module  = $Module
        Applied = $Applied
        Skipped = $Skipped
        Errors  = @($Errors)
    }
}
