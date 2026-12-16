# Scheduled task enabled state as transaction values. Value = Kind 'Task', Data 'Enabled' | 'Disabled'.
# Protected tasks (TrustedInstaller/SYSTEM-only, or deny admins) are never offered.
$script:TaskExcluded = '\Microsoft\Windows\PI\Sqm-Tasks', '\Microsoft\Windows\Application Experience\SdbinstMergeDbTask',
    '\Microsoft\Windows\WindowsAI\*'
# Tasks whose loss the user can notice; everything else is telemetry-only.
$script:TaskHighRisk = @{
    'StartDVR' = 'Game Bar recording may stop'
    'RecommendedTroubleshootingScanner' = 'Automatic troubleshooting recommendations stop'
    'Scheduled' = 'Scheduled diagnostics stop'
    'StartupAppTask' = 'Task Manager startup impact data stops updating'
    'MareBackup' = 'Compatibility data backup stops'
    'FamilySafetyMonitor' = 'Family Safety sync stops'; 'FamilySafetyRefreshTask' = 'Family Safety sync stops'
    'WinSAT' = 'Windows Experience Index benchmark stops'
    'XblGameSaveTask' = 'Xbox cloud save sync stops'
    'MapsToastTask' = 'Maps notifications stop'; 'MapsUpdateTask' = 'Offline maps stop updating'
}
$script:TaskScheduler = $null

function Get-FckTaskFolder($Path) {
    if (!$script:TaskScheduler) {
        $script:TaskScheduler = New-Object -ComObject Schedule.Service
        $script:TaskScheduler.Connect()
    }
    try { return $script:TaskScheduler.GetFolder($(if ($Path -eq '\') { '\' } else { $Path.TrimEnd('\') })) }
    catch {
        # 0x80070002/3: not found. 0x80070005: unreadable at this privilege, so the task is not offered here.
        if ($_.Exception.GetBaseException().HResult -in -2147024894, -2147024893, -2147024891) { return $null }
        throw
    }
}

function Read-FckTask($Path, $Name) {
    $folder = Get-FckTaskFolder $Path
    if (!$folder) { return [pscustomobject]@{ Kind='Absent'; Data=$null } }
    try { $task = $folder.GetTask($Name) }
    catch {
        if ($_.Exception.GetBaseException().HResult -in -2147024894, -2147024893) { return [pscustomobject]@{ Kind='Absent'; Data=$null } }
        Stop-Fck READ_FAILED "$Path$Name" $_.Exception
    }
    return [pscustomobject]@{ Kind='Task'; Data=$(if ($task.Enabled) { 'Enabled' } else { 'Disabled' }) }
}

function Write-FckTask($Path, $Name, $Value) {
    if ($Value.Kind -ne 'Task') { Stop-Fck UNSUPPORTED_VALUE "$Path$Name cannot be set to $($Value.Kind)" }
    $folder = Get-FckTaskFolder $Path
    if (!$folder) { Stop-Fck TASK_WRITE_FAILED "$Path not found" }
    try { $folder.GetTask($Name).Enabled = ($Value.Data -eq 'Enabled') }
    catch { Stop-Fck TASK_WRITE_FAILED "$Path$Name" $_.Exception }
}

function Get-FckTaskActions($Context) {
    $modules = @{}; foreach ($m in $ModuleRegistry) { $modules[$m.Key] = $m.Name }
    $ids = @{}
    foreach ($t in $Context.ServicesTasks.scheduledTasks) {
        $folder = Get-FckTaskFolder $t.path
        if (!$folder) { continue }
        foreach ($task in @($folder.GetTasks(1))) {  # 1 = include hidden
            $full = $t.path + $task.Name
            if ($task.Name -cnotlike $t.pattern -or @($script:TaskExcluded | Where-Object { $full -clike $_ })) { continue }
            $leaf = ($t.path.TrimEnd('\') -split '\\')[-1]
            $id = 'task_' + (($leaf + '_' + $task.Name).Trim('_') -creplace '[^A-Za-z0-9_.-]', '_')
            if ($ids.ContainsKey($id)) { Stop-Fck INVALID_ACTION "Duplicate task id $id" }
            $ids[$id] = $true
            $high = $script:TaskHighRisk[$task.Name]
            [pscustomobject]@{
                Id = $id; Module = $modules[$t.module]; TaskPath = $t.path; Task = $task.Name
                Path = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache\Tree$($t.path.TrimEnd('\'))"; Name = $task.Name
                Target = [pscustomobject]@{ Kind='Task'; Data='Disabled' }
                Default = [pscustomobject]@{ Kind='Task'; Data='Enabled' }
                Impact = "Disable task $full$(if ($high) { ". $high" })"; Risk = $(if ($high) { 'High' } else { 'Medium' })
                Scope = 'Machine/Admin'; Pinned = 'No'; NeedsAdmin = $true
            }
        }
    }
}
