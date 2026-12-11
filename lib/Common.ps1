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
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        if ((Test-Path -LiteralPath $LogFile) -and ((Get-Item -LiteralPath $LogFile).Length -gt 2MB)) {
            Move-Item -LiteralPath $LogFile -Destination "$LogFile.old" -Force -ErrorAction SilentlyContinue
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

function Read-JsoncFile {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Required JSONC file not found: $Path"
    }
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)

    # Pass 1: strip // line comments and /* ... */ block comments outside string literals
    $sb = New-Object System.Text.StringBuilder($raw.Length)
    $inStr = $false; $esc = $false; $inLine = $false; $inBlock = $false
    for ($i = 0; $i -lt $raw.Length; $i++) {
        $ch = $raw[$i]
        $next = if ($i + 1 -lt $raw.Length) { $raw[$i + 1] } else { [char]0 }
        if ($inLine) {
            if ($ch -eq "`n") { $inLine = $false; [void]$sb.Append($ch) }
            continue
        }
        if ($inBlock) {
            if ($ch -eq '*' -and $next -eq '/') { $inBlock = $false; $i++ }
            continue
        }
        if ($inStr) {
            [void]$sb.Append($ch)
            if ($esc) { $esc = $false }
            elseif ($ch -eq '\') { $esc = $true }
            elseif ($ch -eq '"') { $inStr = $false }
            continue
        }
        if ($ch -eq '"') { $inStr = $true; [void]$sb.Append($ch) }
        elseif ($ch -eq '/' -and $next -eq '/') { $inLine = $true; $i++ }
        elseif ($ch -eq '/' -and $next -eq '*') { $inBlock = $true; $i++ }
        else { [void]$sb.Append($ch) }
    }

    # Pass 2: strip trailing commas before } or ] outside string literals
    $pass1 = $sb.ToString()
    $out = New-Object System.Text.StringBuilder($pass1.Length)
    $inStr = $false; $esc = $false
    for ($i = 0; $i -lt $pass1.Length; $i++) {
        $ch = $pass1[$i]
        if ($inStr) {
            [void]$out.Append($ch)
            if ($esc) { $esc = $false }
            elseif ($ch -eq '\') { $esc = $true }
            elseif ($ch -eq '"') { $inStr = $false }
            continue
        }
        if ($ch -eq '"') { $inStr = $true; [void]$out.Append($ch); continue }
        if ($ch -eq ',') {
            $j = $i + 1
            while ($j -lt $pass1.Length -and [char]::IsWhiteSpace($pass1[$j])) { $j++ }
            if ($j -lt $pass1.Length -and ($pass1[$j] -eq '}' -or $pass1[$j] -eq ']')) { continue }
        }
        [void]$out.Append($ch)
    }

    $clean = $out.ToString().Trim()
    if (-not $clean) { return [PSCustomObject]@{} }
    return ($clean | ConvertFrom-Json)
}

function Invoke-NativeSafe {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @()
    )
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $stdOut = New-Object System.Collections.Generic.List[string]
    $stdErr = New-Object System.Collections.Generic.List[string]
    $allOut = New-Object System.Collections.Generic.List[string]
    $exitCode = 0
    try {
        $raw = & $FilePath @ArgumentList 2>&1
        if ($null -ne $LASTEXITCODE) { $exitCode = [int]$LASTEXITCODE }
        foreach ($item in @($raw)) {
            if ($null -eq $item) { continue }
            if ($item -is [System.Management.Automation.ErrorRecord]) {
                $line = $item.ToString()
                $stdErr.Add($line)
                $allOut.Add($line)
            } else {
                $line = [string]$item
                $stdOut.Add($line)
                $allOut.Add($line)
            }
        }
    } catch {
        $exitCode = if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) { [int]$LASTEXITCODE } else { 1 }
        $msg = $_.Exception.Message
        $stdErr.Add($msg)
        $allOut.Add($msg)
    } finally {
        $ErrorActionPreference = $prevEap
    }
    return [PSCustomObject]@{
        ExitCode = $exitCode
        StdOut   = ($stdOut -join [Environment]::NewLine)
        StdErr   = ($stdErr -join [Environment]::NewLine)
        Output   = ($allOut -join [Environment]::NewLine)
        Lines    = @($allOut)
    }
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

function Get-FckRealUserProfiles {
    return @(Get-ChildItem -LiteralPath 'C:\Users' -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notin @('Public', 'Default', 'Default User', 'All Users') } |
        Select-Object -ExpandProperty FullName)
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
    $targets = @(Resolve-FckRegistryPaths -Path $Path)
    if ($targets.Count -eq 0) { return [PSCustomObject]@{ Exists = $false; Value = $null } }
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
        [switch]$IgnoreAccessDenied,
        [string]$LogFile,
        [switch]$Silent
    )
    foreach ($target in @(Resolve-FckRegistryPaths -Path $Path)) {
        if ($DryRun) {
            Write-FckLog -Level 'DRYRUN' -Message "SET REG $target -> $Name ($Type) = $Value" -LogFile $LogFile -Silent:$Silent
            continue
        }
        try {
            if (-not (Test-Path -LiteralPath $target)) {
                New-Item -Path $target -Force -ErrorAction Stop | Out-Null
            }
            New-ItemProperty -LiteralPath $target -Name $Name -PropertyType $Type -Value $Value -Force -ErrorAction Stop | Out-Null
            if ($LogFile) {
                Write-FckLog -Level 'APPLY' -Message "SET REG $target -> $Name ($Type) = $Value" -LogFile $LogFile -Silent:$Silent
            }
        } catch {
            if ($IgnoreAccessDenied) {
                Write-FckLog -Level 'WARN' -Message "Protected registry key skipped ($target\$Name): $($_.Exception.Message)" -LogFile $LogFile -Silent:$Silent
                continue
            }
            throw
        }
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
    foreach ($target in @(Resolve-FckRegistryPaths -Path $Path)) {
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
        if ($LogFile) {
            Write-FckLog -Level 'APPLY' -Message "DEL REG $target -> $Name" -LogFile $LogFile -Silent:$Silent
        }
        $removed = $true
    }
    return $removed
}

function Resolve-FckServices {
    param([Parameter(Mandatory)][string]$Name)
    $op = if ($Name.Contains('*')) { "Name LIKE '$($Name -replace '\*', '%')'" } else { "Name='$Name'" }
    return @(Get-CimInstance -ClassName Win32_Service -Filter $op -ErrorAction SilentlyContinue)
}

function Convert-ServiceStartMode {
    param([string]$Mode)
    switch ($Mode) { 'Auto' { 'Automatic' } 'Manual' { 'Manual' } 'Disabled' { 'Disabled' } default { $Mode } }
}

function Get-ServiceStartModeSafe {
    param([Parameter(Mandatory)][string]$Name)
    if (-not $Name.Contains('*')) {
        $v = Get-RegistryValueSafe -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$Name" -Name 'Start'
        if (-not $v.Exists) { return $null }
        switch ([int]$v.Value) { 2 { return 'Automatic' } 3 { return 'Manual' } 4 { return 'Disabled' } default { return [string]$v.Value } }
    }
    $svcs = @(Resolve-FckServices -Name $Name)
    if ($svcs.Count -eq 0) { return $null }
    foreach ($s in $svcs) {
        $m = Convert-ServiceStartMode -Mode ([string]$s.StartMode)
        if ($m -ne 'Disabled') { return $m }
    }
    return (Convert-ServiceStartMode -Mode ([string]$svcs[0].StartMode))
}

function Set-ServiceStartModeSafe {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][ValidateSet('Automatic', 'Manual', 'Disabled')][string]$StartType, [switch]$StopIfDisabling, [switch]$DryRun, [string]$LogFile, [switch]$Silent)
    if (-not $Name.Contains('*')) {
        $fastCur = Get-ServiceStartModeSafe -Name $Name
        if ($null -eq $fastCur -or $fastCur -eq $StartType) { return $false }
    }
    $svcs = @(Resolve-FckServices -Name $Name)
    if ($svcs.Count -eq 0) { return $false }
    $scMode   = switch ($StartType) { 'Automatic' { 'auto' } 'Manual' { 'demand' } 'Disabled' { 'disabled' } }
    $startNum = switch ($StartType) { 'Automatic' { 2 } 'Manual' { 3 } 'Disabled' { 4 } }
    $changed = $false
    foreach ($svc in $svcs) {
        $current = Convert-ServiceStartMode -Mode ([string]$svc.StartMode)
        if ($current -eq $StartType) { continue }
        if ($DryRun) { Write-FckLog -Level 'DRYRUN' -Message "SET SERVICE $($svc.Name) : $current -> $StartType" -LogFile $LogFile -Silent:$Silent; $changed = $true; continue }
        if ($StopIfDisabling -and $StartType -eq 'Disabled') {
            try { $sc = [System.ServiceProcess.ServiceController]::new($svc.Name); if ($sc.Status -ne 'Stopped') { $sc.Stop(); $sc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(8)) }; $sc.Dispose() } catch {}
        }
        $scRes = Invoke-NativeSafe -FilePath 'sc.exe' -ArgumentList @('config', $svc.Name, 'start=', $scMode)
        if ($scRes.ExitCode -eq 0) {
            Write-FckLog -Level 'APPLY' -Message "SET SERVICE $($svc.Name) : $current -> $StartType" -LogFile $LogFile -Silent:$Silent; $changed = $true
        } else {
            try {
                Set-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$($svc.Name)" -Name 'Start' -Value $startNum -Type DWord -ErrorAction Stop
                Write-FckLog -Level 'APPLY' -Message "SET SERVICE (REG FALLBACK) $($svc.Name) : $current -> $StartType" -LogFile $LogFile -Silent:$Silent; $changed = $true
            } catch {
                Write-FckLog -Level 'WARN' -Message "SET SERVICE FAILED $($svc.Name) (sc exit=$($scRes.ExitCode)): $($_.Exception.Message)" -LogFile $LogFile -Silent:$Silent
            }
        }
    }
    return $changed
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
