# FCKWIN Module: Watchdog (ACL-locked C:\ProgramData\FCKWIN deployment + SYSTEM Scheduled Task 03:00 & WU Event 19/20)

Set-StrictMode -Version Latest

$script:DeployRoot = 'C:\ProgramData\FCKWIN'
$script:TaskFolder = '\FCKWIN'
$script:TaskName   = 'SelfHeal'

function Set-ProgramDataAclLock {
    param([string]$Path, [switch]$DryRun, [string]$LogFile, [switch]$Silent)
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "LOCK ACL on $Path (SYSTEM/Admins FullControl, Users ReadOnly)" -LogFile $LogFile -Silent:$Silent
        return
    }
    $sidAdmins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $sidSystem = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
    $sidUsers  = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-545')
    $inherit   = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $prop      = [System.Security.AccessControl.PropagationFlags]::None

    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetOwner($sidAdmins)
    $acl.SetAccessRuleProtection($true, $false)
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sidSystem, 'FullControl', $inherit, $prop, 'Allow')))
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sidAdmins, 'FullControl', $inherit, $prop, 'Allow')))
    $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sidUsers,  'ReadAndExecute', $inherit, $prop, 'Allow')))
    [System.IO.Directory]::SetAccessControl($Path, $acl)
}

function Test-Watchdog {
    param([Parameter(Mandatory)]$Context)
    $items = @()
    $task = Get-ScheduledTask -TaskPath "$script:TaskFolder\" -TaskName $script:TaskName -ErrorAction SilentlyContinue
    if (-not $task) {
        $items += "Watchdog Scheduled Task $script:TaskFolder\$script:TaskName not installed"
    } elseif ($task.State -eq 'Disabled') {
        $items += "Watchdog Scheduled Task $script:TaskFolder\$script:TaskName is Disabled"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $script:DeployRoot 'fckwin.ps1'))) {
        $items += "Watchdog runtime not deployed to $script:DeployRoot"
    }
    return (New-FckAuditResult -Module 'Watchdog' -Items $items)
}

function Invoke-Watchdog {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    $cfg = $Context.Profile.modules.watchdog
    $dailyTime = if ($cfg.dailyTime) { [string]$cfg.dailyTime } else { '03:00' }

    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "DEPLOY FCKWIN runtime -> $script:DeployRoot (ACL-locked)" -LogFile $Context.LogFile -Silent:$Context.Silent
        Write-FckLog -Level 'DRYRUN' -Message "REGISTER SYSTEM Task $script:TaskFolder\$script:TaskName (Daily $dailyTime + Logon +1m + WU Event ID 19/20)" -LogFile $Context.LogFile -Silent:$Context.Silent
        return (New-FckActionResult -Module 'Watchdog' -Applied 2)
    }

    # Warn if 0 enforcement modules are enabled so Watchdog is never deployed dead
    $enabledCount = 0
    foreach ($p in $Context.Profile.modules.PSObject.Properties) {
        if ($p.Name -ne 'watchdog' -and $p.Name -ne 'maintenance' -and $p.Value.enabled) { $enabledCount++ }
    }
    if ($enabledCount -eq 0) {
        Write-FckLog -Level 'WARN' -Message 'Watchdog warning: 0 enforcement modules are enabled in profile.json! Enable modules (e.g. Edge) so Watchdog actually heals drift.' -LogFile $Context.LogFile -Silent:$Context.Silent
    }

    # 1. Deploy runtime scripts & config into ACL-locked C:\ProgramData\FCKWIN
    foreach ($dir in @($script:DeployRoot, (Join-Path $script:DeployRoot 'logs'))) {
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    }
    if ($Context.RootDir.TrimEnd('\') -ine $script:DeployRoot.TrimEnd('\')) {
        Copy-Item -LiteralPath (Join-Path $Context.RootDir 'fckwin.ps1') -Destination (Join-Path $script:DeployRoot 'fckwin.ps1') -Force
        foreach ($sub in @('config', 'lib', 'modules')) {
            $dst = Join-Path $script:DeployRoot $sub
            if (-not (Test-Path -LiteralPath $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
            Copy-Item -Path (Join-Path $Context.RootDir "$sub\*") -Destination $dst -Recurse -Force
        }
    }
    Set-ProgramDataAclLock -Path $script:DeployRoot -LogFile $Context.LogFile -Silent:$Context.Silent

    # 2. Register SYSTEM Scheduled Task via COM Schedule.Service (supports EventTrigger XML natively in PS 5.1)
    $svc = New-Object -ComObject 'Schedule.Service'
    $svc.Connect()
    $rootFolder = $svc.GetFolder('\')
    try {
        $folder = $rootFolder.GetFolder($script:TaskFolder)
    } catch {
        $folder = $rootFolder.CreateFolder($script:TaskFolder)
    }

    $td = $svc.NewTask(0)
    $td.RegistrationInfo.Description = 'FCKWIN Self-Healing Watchdog: silent drift cleanup nightly and after Windows Update.'
    $td.RegistrationInfo.Author = 'FCKWIN'
    $td.Principal.UserId = 'NT AUTHORITY\SYSTEM'
    $td.Principal.LogonType = 5   # TASK_LOGON_SERVICE_ACCOUNT
    $td.Principal.RunLevel  = 1   # TASK_RUNLEVEL_HIGHEST

    $td.Settings.Enabled = $true
    $td.Settings.StartWhenAvailable = $true
    $td.Settings.DisallowStartIfOnBatteries = $false
    $td.Settings.StopIfGoingOnBatteries = $false
    $td.Settings.AllowDemandStart = $true
    $td.Settings.ExecutionTimeLimit = 'PT30M'

    # Trigger 1: Daily at configured time (default 03:00)
    $tDaily = $td.Triggers.Create(2) # TASK_TRIGGER_DAILY
    $tDaily.StartBoundary = (Get-Date).ToString('yyyy-MM-dd') + "T${dailyTime}:00"
    $tDaily.DaysInterval = 1
    $tDaily.Enabled = $true

    # Trigger 2: Logon (+1 min delay) so any overnight/reboot CBS resurrection is killed immediately
    $tLogon = $td.Triggers.Create(9) # TASK_TRIGGER_LOGON
    $tLogon.Delay = 'PT1M'
    $tLogon.Enabled = $true

    # Trigger 3: WindowsUpdateClient Event ID 19 (install success) / 20 (install failure)
    if ($cfg.onWindowsUpdateEvent) {
        $tEvent = $td.Triggers.Create(0) # TASK_TRIGGER_EVENT
        $tEvent.Subscription = "<QueryList><Query Id='0' Path='System'><Select Path='System'>*[System[Provider[@Name='Microsoft-Windows-WindowsUpdateClient'] and (EventID=19 or EventID=20)]]</Select></Query></QueryList>"
        $tEvent.Delay = 'PT2M'
        $tEvent.Enabled = $true
    }

    $action = $td.Actions.Create(0) # TASK_ACTION_EXEC
    $action.Path = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
    $action.Arguments = "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script:DeployRoot\fckwin.ps1`" -Apply -Silent"

    $folder.RegisterTaskDefinition($script:TaskName, $td, 6, 'SYSTEM', $null, 5) | Out-Null
    Write-FckLog -Level 'APPLY' -Message "Watchdog installed: $script:TaskFolder\$script:TaskName (Daily $dailyTime + Logon +1m + WU Event 19/20)" -LogFile $Context.LogFile -Silent:$Context.Silent
    return (New-FckActionResult -Module 'Watchdog' -Applied 2)
}

function Undo-Watchdog {
    param([Parameter(Mandatory)]$Context, [switch]$DryRun)
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "REMOVE Scheduled Task $script:TaskFolder\$script:TaskName" -LogFile $Context.LogFile -Silent:$Context.Silent
        return (New-FckActionResult -Module 'Watchdog' -Applied 1)
    }
    Unregister-ScheduledTask -TaskPath "$script:TaskFolder\" -TaskName $script:TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-FckLog -Level 'UNDO' -Message "Watchdog removed: $script:TaskFolder\$script:TaskName" -LogFile $Context.LogFile -Silent:$Context.Silent
    return (New-FckActionResult -Module 'Watchdog' -Applied 1)
}
