Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$RootDir = Split-Path $PSScriptRoot

# Load core libraries
. (Join-Path $RootDir 'lib\Common.ps1')
. (Join-Path $RootDir 'lib\PolicyEngine.ps1')
. (Join-Path $RootDir 'lib\Backup.ps1')
. (Join-Path $RootDir 'lib\EdgeHelpers.ps1')
. (Join-Path $RootDir 'lib\PolicyFile.ps1')
. (Join-Path $RootDir 'lib\Services.ps1')
. (Join-Path $RootDir 'lib\Tasks.ps1')

# Load modules
$ModuleRegistry = @(
    @{ Key = 'edge';              Name = 'Edge';              File = 'modules\Edge.ps1' },
    @{ Key = 'ai';                Name = 'AI';                File = 'modules\AI.ps1' },
    @{ Key = 'oneDrive';          Name = 'OneDrive';          File = 'modules\OneDrive.ps1' },
    @{ Key = 'appx';              Name = 'Appx';              File = 'modules\Appx.ps1' },
    @{ Key = 'adsAndUI';          Name = 'AdsAndUI';          File = 'modules\AdsAndUI.ps1' },
    @{ Key = 'telemetry';         Name = 'Telemetry';         File = 'modules\Telemetry.ps1' },
    @{ Key = 'windowsUpdate';     Name = 'WindowsUpdate';     File = 'modules\WindowsUpdate.ps1' },
    @{ Key = 'watchdog';          Name = 'Watchdog';          File = 'modules\Watchdog.ps1' },
    @{ Key = 'shellUX';           Name = 'ShellUX';           File = 'modules\ShellUX.ps1' },
    @{ Key = 'thirdPartyPrivacy'; Name = 'ThirdPartyPrivacy'; File = 'modules\ThirdPartyPrivacy.ps1' },
    @{ Key = 'performance';       Name = 'Performance';       File = 'modules\Performance.ps1' },
    @{ Key = 'maintenance';       Name = 'Maintenance';       File = 'modules\Maintenance.ps1' }
)
foreach ($m in $ModuleRegistry) {
    . (Join-Path $RootDir $m.File)
}

function New-FckContext {
    $os = Get-FckOsInfo
    return [PSCustomObject]@{
        RootDir       = $RootDir
        ProfilePath   = Join-Path $RootDir 'config\profile.json'
        Profile       = Read-JsonFile -Path (Join-Path $RootDir 'config\profile.json')
        Policies      = Read-JsonFile -Path (Join-Path $RootDir 'config\policies.json')
        AppsBlacklist = Read-JsonFile -Path (Join-Path $RootDir 'config\apps-blacklist.json')
        ServicesTasks = Read-JsonFile -Path (Join-Path $RootDir 'config\services-tasks.json')
        OsInfo        = $os
        BackupDir     = Join-Path $RootDir 'backups'
        LogFile       = $null
        Silent        = $false
    }
}
