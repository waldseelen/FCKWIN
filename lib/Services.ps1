# Service start types as transaction values. Value = Kind 'Service', Data = start mode (Start + DelayedAutostart).
# Writes go through the SCM (sc.exe): some service keys deny admins registry write access.
$script:StartModes = @{ Automatic = 'auto'; AutomaticDelayed = 'delayed-auto'; Manual = 'demand'; Disabled = 'disabled' }

# Catalog: name -> 'Risk|What disabling it does'. Services not listed here are never offered.
$script:ServiceCatalog = @{
    'DiagTrack' = 'Medium|Stop Connected User Experiences and Telemetry'
    'dmwappushservice' = 'Medium|Stop the WAP push telemetry router'
    'WerSvc' = 'Medium|Stop Windows Error Reporting'
    'wercplsupport' = 'Medium|Stop the Problem Reports control panel support'
    'RetailDemo' = 'Medium|Stop the retail demo service'
    'diagsvc' = 'Medium|Stop the diagnostic executor'
    'WalletService' = 'Medium|Stop the legacy Wallet service'
    'InventorySvc' = 'Medium|Stop compatibility inventory collection'
    'whesvc' = 'Medium|Stop Windows health and experience telemetry'
    'ADPSvc' = 'Medium|Stop the aggregated data platform'
    'GraphicsPerfSvc' = 'Medium|Stop GPU performance telemetry'
    'wuqisvc' = 'Medium|Stop usage and quality insights'
    'FvSvc' = 'Medium|Stop NVIDIA FrameView SDK'
    'AMD Crash Defender Service' = 'Medium|Stop AMD crash telemetry'
    'HPAppHelperCap' = 'Medium|Stop HP app helper. HP apps may lose features'
    'HPDiagsCap' = 'Medium|Stop HP diagnostics. HP Support Assistant may lose features'
    'HPNetworkCap' = 'Medium|Stop HP network telemetry'
    'HPOmenCap' = 'Medium|Stop HP OMEN telemetry. OMEN Gaming Hub may lose features'
    'HPSysInfoCap' = 'Medium|Stop HP system info telemetry'
    'HpTouchpointAnalyticsService' = 'Medium|Stop HP Touchpoint analytics'
    'RemoteRegistry' = 'Medium|Keep Remote Registry off'
    'NetTcpPortSharing' = 'Medium|Keep Net.Tcp port sharing off'
    'AppVClient' = 'Medium|Keep App-V client off'
    'UevAgentService' = 'Medium|Keep UE-V agent off'
    'DialogBlockingService' = 'Medium|Keep dialog blocking service off'
    'shpamsvc' = 'Medium|Keep shared PC account manager off'
    'AssignedAccessManagerSvc' = 'Medium|Stop kiosk assigned access'
    'TrkWks' = 'Medium|Stop distributed link tracking. Moved-file shortcuts may break'
    'wisvc' = 'High|Stop Windows Insider service. Insider builds stop working'
    'MapsBroker' = 'High|Stop offline maps download'
    'SEMgrSvc' = 'High|Stop payments and NFC'
    'PhoneSvc' = 'High|Stop telephony state service'
    'PcaSvc' = 'High|Stop Program Compatibility Assistant'
    'TroubleshootingSvc' = 'High|Stop recommended troubleshooting'
    'WdiSystemHost' = 'High|Stop diagnostic system host. Troubleshooters may fail'
    'DPS' = 'High|Stop Diagnostic Policy Service. Network troubleshooting may fail'
    'CDPSvc' = 'High|Stop Connected Devices Platform. Nearby Share and Phone Link stop'
    'lfsvc' = 'High|Stop geolocation. Location-based apps stop'
    'RemoteAccess' = 'High|Stop routing and remote access'
    'TermService' = 'High|Stop Remote Desktop. Incoming RDP stops'
    'CscService' = 'High|Stop Offline Files'
    'SysMain' = 'High|Stop SysMain (Superfetch). App launch may slow on HDDs'
    'WSearch' = 'High|Stop Windows Search indexing. Start and Explorer search get slow or incomplete'
    'Spooler' = 'High|Stop the print spooler. Printing and Print to PDF stop'
    'tzautoupdate' = 'High|Stop automatic time zone updates'
    'SCardSvr' = 'High|Stop smart card service. Smart card sign-in stops'
    'ScDeviceEnum' = 'High|Stop smart card device enumeration'
    'SCPolicySvc' = 'High|Stop smart card removal policy'
    'DusmSvc' = 'High|Stop data usage service. Metered connection limits stop'
    'StiSvc' = 'High|Stop Windows Image Acquisition. Scanners and some cameras stop'
    'SSDPSRV' = 'High|Stop SSDP discovery. UPnP and network device discovery stop'
    'AmdPpkgSvc' = 'High|Stop AMD provisioning package service'
    'WSAIFabricSvc' = 'High|Stop the local Windows AI fabric'
    'Netlogon' = 'High|Stop Netlogon. Domain sign-in breaks; keep enabled on domain PCs'
    'XblAuthManager' = 'High|Stop Xbox Live auth. Game Pass and Store game sign-in stop'
    'XblGameSave' = 'High|Stop Xbox cloud saves'
    'XboxNetApiSvc' = 'High|Stop Xbox Live networking'
    'XboxGipSvc' = 'High|Stop Xbox accessory input management'
}

function ConvertTo-FckStartMode($Start, $Delayed) {
    switch ([int]$Start) {
        0 { 'Boot' } 1 { 'System' } 3 { 'Manual' } 4 { 'Disabled' }
        2 { if ([int]$Delayed -eq 1) { 'AutomaticDelayed' } else { 'Automatic' } }
        default { Stop-Fck READ_FAILED "Unknown start type $Start" }
    }
}

function Read-FckService($Name) {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("SYSTEM\CurrentControlSet\Services\$Name")
    if (!$key) { return [pscustomobject]@{ Kind='Absent'; Data=$null } }
    try {
        $start = $key.GetValue('Start')
        if ($null -eq $start) { Stop-Fck READ_FAILED "$Name has no Start value" }
        return [pscustomobject]@{ Kind='Service'; Data=(ConvertTo-FckStartMode $start $key.GetValue('DelayedAutostart', 0)) }
    } finally { $key.Dispose() }
}

function Write-FckService($Name, $Value) {
    if ($Value.Kind -ne 'Service' -or !$script:StartModes.ContainsKey($Value.Data)) {
        Stop-Fck UNSUPPORTED_VALUE "$Name cannot be set to $($Value.Kind) [$($Value.Data)]"
    }
    $out = & "$env:SystemRoot\System32\sc.exe" config $Name start= $script:StartModes[$Value.Data] 2>&1
    if ($LASTEXITCODE -ne 0) { Stop-Fck SERVICE_WRITE_FAILED "$Name exit $LASTEXITCODE $($out -join ' ')" }
}

function Get-FckServiceActions($Context) {
    $modules = @{}; foreach ($m in $ModuleRegistry) { $modules[$m.Key] = $m.Name }
    foreach ($s in $Context.ServicesTasks.services) {
        if (!$script:ServiceCatalog.ContainsKey($s.name)) { continue }
        if ((Read-FckService $s.name).Kind -eq 'Absent') { continue }  # not installed on this machine
        $risk, $impact = $script:ServiceCatalog[$s.name] -split '\|', 2
        [pscustomobject]@{
            Id = 'svc_' + ($s.name -creplace '[^A-Za-z0-9_.-]', '_'); Module = $modules[$s.module]
            Path = "HKLM:\SYSTEM\CurrentControlSet\Services\$($s.name)"; Name = 'Start'; Service = $s.name
            Target = [pscustomobject]@{ Kind='Service'; Data=$s.targetStartType }
            Default = [pscustomobject]@{ Kind='Service'; Data=$s.originalStartType }
            Impact = $impact; Risk = $risk; Scope = 'Machine/Admin'; Pinned = 'No'; NeedsAdmin = $true
        }
    }
}

# Per-user service templates (Type 96): Windows clones a <name>_<LUID> instance per sign-in from this key,
# so the template Start value is the one durable switch. sc.exe refuses templates; write the DWord directly.
$script:TemplateCatalog = @{
    BcastDVRUserService = 'Low|Game DVR per-user capture service stops. Game Bar recording stops'
    CDPUserSvc = 'Medium|Connected Devices per-user service stops. Phone Link, Nearby sharing and timeline sync stop'
    MessagingService = 'Low|Text messaging sync service stops'
    OneSyncSvc = 'High|Sync host stops. Mail, Calendar and People app sync stop'
    PimIndexMaintenanceSvc = 'Medium|Contact data indexing stops. Contact search in Mail and People may degrade'
    UnistoreSvc = 'High|User data storage service stops. Mail, Calendar and People apps may not load data'
    UserDataSvc = 'High|User data access service stops. Mail, Calendar and People apps may not load data'
}

function Get-FckTemplateServiceActions($Context) {
    $modules = @{}; foreach ($m in $ModuleRegistry) { $modules[$m.Key] = $m.Name }
    foreach ($s in @($Context.ServicesTasks.userTemplateServices)) {
        if (!$script:TemplateCatalog.ContainsKey($s.name)) { continue }
        $item = [pscustomobject]@{
            Id = 'usvc_' + $s.name; Module = $modules[$s.module]
            Path = "HKLM:\SYSTEM\CurrentControlSet\Services\$($s.name)"; Name = 'Start'
            Target = [pscustomobject]@{ Kind='DWord'; Data=4 }
            Default = [pscustomobject]@{ Kind='DWord'; Data=[int]$s.originalStart }
            Impact = ''; Risk = ''; Scope = 'Machine/Admin'; Pinned = 'No'; NeedsAdmin = $true
        }
        if ((Read-FckValue $item).Kind -eq 'Absent') { continue }  # template not present on this build
        $item.Risk, $item.Impact = $script:TemplateCatalog[$s.name] -split '\|', 2
        $item.Impact += '. Takes effect at next sign-in'
        $item
    }
}
