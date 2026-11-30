#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path (Get-Location) ('PCManager-Diagnostics-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))),
    [string]$PCManagerDirectory = '',
    [ValidateSet('Unknown', 'DiscoveryFailed', 'QrFailed', 'BluetoothOnly', 'BluetoothCollaborationWorksQrFails')]
    [string]$Symptom = 'Unknown',
    [ValidateRange(1, 1440)]
    [int]$LastMinutes = 30,
    [switch]$LibraryOnly
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

function Get-SupportState {
    param([string]$Value)
    if ($Value -match '^(?i:Not supported|No|False|\u4e0d\u652f\u6301|\u5426)\s*$') { return 'NotSupported' }
    if ($Value -match '^(?i:Supported|Yes|True|\u652f\u6301|\u662f)\s*$') { return 'Supported' }
    return 'Unknown'
}

function ConvertFrom-WirelessCapabilities {
    param([string]$Text)
    $facts = @()
    foreach ($line in ($Text -split '\r?\n')) {
        # Only retain capability labels and normalized values, never interface IDs.
        if ($line -match '^\s*(Wi-Fi\s*Direct\s+[^:\uFF1A]+)\s*[:\uFF1A]\s*(.+?)\s*$') {
            $label = $Matches[1].Trim()
            $value = $Matches[2].Trim()
            $role = if ($label -match '(?i)^Wi-Fi\s*Direct\s+GO$') { 'GO' }
                elseif ($label -match '(?i)^Wi-Fi\s*Direct\s+(Client|\u5ba2\u6237\u7aef)$') { 'Client' }
                elseif ($label -match '(?i)^Wi-Fi\s*Direct\s+(Device|\u8bbe\u5907)$') { 'Device' }
                else { 'Unknown' }
            if ($role -ne 'Unknown') {
                $facts += [pscustomobject]@{ Role = $role; Support = (Get-SupportState $value) }
            }
        }
    }
    # A capability from one adapter must not be attributed to every adapter.
    return $facts
}

function Get-LogSignals {
    param([string]$Text)
    # Export categories and counts only. Raw log messages can contain credentials.
    $patterns = [ordered]@{
        PatchStartup = 'Runtime patch startup:'
        HooksInstalled = 'Version hooks installed'
        HookFailure = 'Enabling runtime hook failed|Hook initialization failed'
        FirmwarePrepared = 'Firmware identity prepared:'
        ArchitectureMismatch = 'ArchMismatch'
        AccessDenied = 'ERROR_ACCESS_DENIED|access (?:is )?denied|\u62d2\u7edd\u8bbf\u95ee'
        WifiDirectMention = 'Wi-?Fi.?Direct|WFD|P2P'
        NetworkErrorMention = 'WSAECONNRESET|10054|network (?:error|unreachable)'
    }
    $signals = [ordered]@{}
    foreach ($entry in $patterns.GetEnumerator()) {
        $signals[$entry.Key] = [regex]::Matches($Text, $entry.Value, 'IgnoreCase').Count
    }
    return [pscustomobject]$signals
}

function Invoke-NetshReadOnly {
    param([ValidateSet('drivers', 'wirelesscapabilities')][string]$Query)
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = Join-Path $env:SystemRoot 'System32\netsh.exe'
    $info.Arguments = 'wlan show ' + $Query
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    # netsh follows the console output code page, which can differ from the OS locale.
    $encoding = [Console]::OutputEncoding
    $info.StandardOutputEncoding = $encoding
    $info.StandardErrorEncoding = $encoding
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $info
    try {
        [void]$process.Start()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(15000)) {
            $process.Kill()
            return [pscustomobject]@{ Status = 'TimedOut'; Text = ''; AccessDeniedHint = $false }
        }
        $text = $stdout.GetAwaiter().GetResult() + "`n" + $stderr.GetAwaiter().GetResult()
        $status = if ($process.ExitCode -eq 0) { 'Completed' } else { 'Failed' }
        return [pscustomobject]@{
            Status = $status
            Text = $text
            AccessDeniedHint = ($text -match '(?i)access (?:is )?denied|ERROR_ACCESS_DENIED|\u62d2\u7edd\u8bbf\u95ee')
        }
    } finally {
        $process.Dispose()
    }
}

function Read-ConsentValue {
    param([string]$Path)
    try {
        $value = (Get-ItemProperty -LiteralPath $Path -Name Value -ErrorAction Stop).Value
        if ($value -in @('Allow', 'Deny')) { return $value }
    } catch { }
    return 'Unknown'
}

function Get-ConnectionFindings {
    param($Report)
    $findings = New-Object 'System.Collections.Generic.List[object]'
    function Add-Finding([string]$Code, [string]$Level, [string]$Message) {
        $findings.Add([pscustomobject]@{ Code = $Code; Level = $Level; Message = $Message })
    }
    if ($Report.Symptom -eq 'BluetoothOnly') {
        Add-Finding 'BLUETOOTH_SCOPE_UNKNOWN' 'Info' 'Bluetooth pairing alone does not verify PCManager collaboration or Wi-Fi Direct. Record whether screen sharing actually works.'
    }
    if ($Report.Symptom -eq 'BluetoothCollaborationWorksQrFails') {
        Add-Finding 'QR_PATH_DIFFERENCE' 'Check' 'Collaboration reportedly works via Bluetooth discovery. Compare the QR entry point, phone scanner, authorization and same-session logs before blaming hardware.'
    }
    if ($Report.Windows.Build -lt 22000) {
        Add-Finding 'WIN10_NOT_A_ROOT_CAUSE' 'Info' 'Windows 10 alone does not establish the cause. Record the exact build and reproduce each connection method separately.'
    }
    foreach ($name in @('WlanSvc', 'bthserv')) {
        $service = @($Report.Services | Where-Object { $_.Name -eq $name })
        if ($service.Count -eq 1 -and $service[0].State -ne 'Running' -and $service[0].State -ne 'Unknown') {
            Add-Finding ($name.ToUpperInvariant() + '_NOT_RUNNING') 'Check' "$name is not running at collection time; inspect its state while reproducing. This script does not start services."
        }
    }
    if (@($Report.Adapters).Count -eq 0) {
        Add-Finding 'ADAPTER_QUERY_EMPTY' 'Unknown' 'No adapters were returned. This may reflect query failure or permissions; it is not proof that hardware is absent.'
    }
    if (@($Report.Adapters | Where-Object { $_.WirelessCandidate -eq $true -and $_.Enabled -eq $false }).Count -gt 0) {
        Add-Finding 'WIRELESS_ADAPTER_DISABLED' 'Check' 'A likely wireless adapter is disabled. An Ethernet connection does not establish that WLAN is enabled.'
    }
    if (@($Report.Adapters | Where-Object { $null -ne $_.DeviceErrorCode -and $_.DeviceErrorCode -ne 0 }).Count -gt 0) {
        Add-Finding 'NETWORK_DEVICE_ERROR' 'Check' 'A physical network adapter reports a device error. Inspect Device Manager; it may be unrelated to the wireless adapter.'
    }
    if (@($Report.Wireless.Capabilities).Count -eq 0 -or @($Report.Wireless.Capabilities | Where-Object { $_.Support -eq 'Unknown' }).Count -gt 0) {
        Add-Finding 'WIFI_DIRECT_UNKNOWN' 'Unknown' 'Wi-Fi Direct capabilities could not be parsed. Unsupported output language, driver, permissions and service state require separate checks.'
    } elseif (@($Report.Wireless.Capabilities | Where-Object { $_.Support -eq 'NotSupported' }).Count -gt 0) {
        Add-Finding 'WIFI_DIRECT_ROLE_LIMIT' 'Check' 'At least one reported Wi-Fi Direct role is unsupported. Results can span multiple adapters; this does not prove every adapter is incompatible.'
    }
    if ($Report.Wireless.AccessDeniedHint) {
        Add-Finding 'WLAN_ACCESS_DENIED' 'Check' 'A WLAN query reported access denied. Check policy and permissions; recent Windows WLAN location-consent behavior is version-dependent.'
    }
    if ($Report.Location.User -eq 'Deny' -or $Report.Location.Machine -eq 'Deny') {
        Add-Finding 'LOCATION_DENIED' 'Check' 'A location consent entry is denied. This is a candidate on affected Windows versions, not a confirmed Windows 10 QR failure cause.'
    }
    if (-not $Report.Installation.PatchExists) {
        Add-Finding 'PATCH_NOT_FOUND' 'Check' 'The runtime patch was not found at the inspected installation path. Verify that path before reinstalling a patch.'
    } elseif ($Report.Installation.PatchHash -ne $Report.Installation.ExpectedTest1PatchHash) {
        Add-Finding 'PATCH_OTHER_BUILD' 'Check' 'The patch hash differs from pcmanager14-test1, or hashing failed. This may be another build; do not assume corruption.'
    }
    if ($Report.Runtime.ModuleObservation -ne 'Observed') {
        Add-Finding 'PATCH_LOAD_UNCONFIRMED' 'Unknown' 'Current PCManager patch loading was not confirmed. A file on disk or an older log does not prove current loading.'
    }
    foreach ($name in @('HwDistributedMainService', 'HiConnectivityService', 'HMSCoreService')) {
        $service = @($Report.Services | Where-Object { $_.Name -eq $name })
        if ($service.Count -eq 1 -and $service[0].State -eq 'Missing') {
            Add-Finding ($name.ToUpperInvariant() + '_MISSING') 'Check' "$name was not found. Compare components with the same PCManager version; service names may differ by version."
        } elseif ($service.Count -eq 1 -and $service[0].State -eq 'Stopped') {
            Add-Finding ($name.ToUpperInvariant() + '_STOPPED') 'Check' "$name is stopped. Some services start on demand; reproduce first and compare, rather than enabling every service."
        }
    }
    Add-Finding 'NO_AUTOMATIC_ROOT_CAUSE' 'Info' 'This report identifies candidates only. QR generation, phone decoding, authorization and network establishment still require matching failure-time evidence.'
    return $findings.ToArray()
}

function Invoke-PCManagerDiagnostics {
    param([string]$Destination, [string]$InstallDirectory, [string]$ReportedSymptom, [int]$WindowMinutes)
    $probeErrors = New-Object 'System.Collections.Generic.List[object]'
    function Read-Probe([string]$Name, [scriptblock]$Action) {
        try { & $Action } catch {
            # Exception messages can contain local paths, account names and IDs.
            $probeErrors.Add([pscustomobject]@{ Probe = $Name; ErrorType = $_.Exception.GetType().Name })
        }
    }
    $os = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $build = [int]$os.CurrentBuildNumber
    $displayVersion = if ($os.PSObject.Properties['DisplayVersion']) { [string]$os.DisplayVersion } else { [string]$os.ReleaseId }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    $isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $adapters = @(Read-Probe 'NetworkAdapters' {
        Get-CimInstance Win32_NetworkAdapter | Where-Object { $_.PhysicalAdapter -eq $true } | ForEach-Object {
            [pscustomobject]@{
                Model = [string]$_.Description
                Manufacturer = [string]$_.Manufacturer
                WirelessCandidate = ($_.Description -match '(?i)Wireless|Wi-Fi|802\.11|\u65e0\u7ebf')
                Enabled = $_.NetEnabled
                ConnectionStatus = $_.NetConnectionStatus
                DeviceErrorCode = $_.ConfigManagerErrorCode
            }
        }
    })
    $drivers = @(Read-Probe 'NetworkDrivers' {
        Get-CimInstance Win32_PnPSignedDriver -Filter "DeviceClass='NET'" |
            Where-Object { $_.DeviceName -match 'Intel|Realtek|MediaTek|Qualcomm|Broadcom|Wireless|Wi-Fi|802\.11' } |
            ForEach-Object { [pscustomobject]@{ Model = $_.DeviceName; Version = $_.DriverVersion; Provider = $_.DriverProviderName } }
    })
    $bluetooth = @(Read-Probe 'Bluetooth' {
        Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Bluetooth'" |
            Where-Object { $_.Service -match '^(BTHUSB|ibtusb|ibtusbfilter|RtkBtFilter|mtkbtfilter)$' } |
            ForEach-Object { [pscustomobject]@{ Model = $_.Name; Status = $_.Status; DeviceErrorCode = $_.ConfigManagerErrorCode } }
    })
    $services = @()
    $serviceNames = @('WlanSvc', 'bthserv', 'icssvc', 'MBAMainService', 'HwPCCoreService', 'HwDistributedMainService', 'HiConnectivityService', 'HMSCoreService')
    $allServices = @(Read-Probe 'Services' { Get-CimInstance Win32_Service })
    foreach ($name in $serviceNames) {
        $item = @($allServices | Where-Object { $_.Name -eq $name })
        if ($item.Count -eq 1) {
            $services += [pscustomobject]@{ Name = $name; State = $item[0].State; StartMode = $item[0].StartMode }
        } else {
            $state = if ($allServices.Count -eq 0) { 'Unknown' } else { 'Missing' }
            $services += [pscustomobject]@{ Name = $name; State = $state; StartMode = 'Unknown' }
        }
    }
    $nativeDrivers = Read-Probe 'WlanDriverQuery' { Invoke-NetshReadOnly drivers }
    $nativeCaps = Read-Probe 'WlanCapabilityQuery' { Invoke-NetshReadOnly wirelesscapabilities }
    $caps = @()
    $denied = $false
    $queryStatuses = [ordered]@{ Drivers = 'Unknown'; Capabilities = 'Unknown' }
    if ($null -ne $nativeDrivers) { $queryStatuses.Drivers = $nativeDrivers.Status; $denied = $nativeDrivers.AccessDeniedHint }
    if ($null -ne $nativeCaps) {
        $queryStatuses.Capabilities = $nativeCaps.Status
        $caps = @(ConvertFrom-WirelessCapabilities $nativeCaps.Text)
        $denied = $denied -or $nativeCaps.AccessDeniedHint
    }
    $profiles = @(Read-Probe 'FirewallProfiles' {
        Get-NetFirewallProfile | ForEach-Object { [pscustomobject]@{ Profile = [string]$_.Name; Enabled = [bool]$_.Enabled } }
    })
    $inspectingDefaultDirectory = -not [bool]$InstallDirectory
    if (-not $InstallDirectory) {
        $programFilesRoot = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
        $InstallDirectory = Join-Path $programFilesRoot 'Huawei\PCManager'
    }
    $InstallDirectory = [IO.Path]::GetFullPath($InstallDirectory)
    $patchPath = Join-Path $InstallDirectory 'version.dll'
    $exePath = Join-Path $InstallDirectory 'PCManager.exe'
    $patchExists = Test-Path -LiteralPath $patchPath -PathType Leaf
    $patchHash = ''
    if ($patchExists) { $patchHash = [string](Read-Probe 'PatchHash' { (Get-FileHash -LiteralPath $patchPath -Algorithm SHA256).Hash }) }
    $versionCandidates = @(Read-Probe 'ProductVersionCandidates' {
        foreach ($file in @('config\AppUpdateStatus.xml', 'config\product_adapter_version.xml')) {
            $filePath = Join-Path $InstallDirectory $file
            if (Test-Path -LiteralPath $filePath -PathType Leaf) {
                $fileItem = Get-Item -LiteralPath $filePath
                if ($fileItem.Length -le 1MB) {
                    $content = Get-Content -LiteralPath $filePath -Raw
                    [regex]::Matches($content, '\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,6}(?:\(C\d{1,8}(?:D\d{1,8})?\))?') |
                        ForEach-Object { $_.Value }
                }
            }
        }
    } | Sort-Object -Unique)
    $resourceVersion = Read-Probe 'ExecutableResourceVersion' {
        if (Test-Path -LiteralPath $exePath -PathType Leaf) { (Get-Item -LiteralPath $exePath).VersionInfo.FileVersion }
    }
    $moduleObservation = 'NoRunningProcess'
    $processes = @(Get-Process -Name PCManager -ErrorAction SilentlyContinue)
    if ($processes.Count -gt 0) {
        $moduleObservation = 'NotObserved'
        foreach ($process in $processes) {
            try {
                foreach ($module in $process.Modules) {
                    if ([string]::Equals($module.FileName, $patchPath, [StringComparison]::OrdinalIgnoreCase)) {
                        $moduleObservation = 'Observed'
                    }
                }
            } catch {
                if ($moduleObservation -ne 'Observed') { $moduleObservation = 'AccessDeniedOrExited' }
            }
        }
    }
    $logSummary = @(Read-Probe 'RecentPatchLogs' {
        $cache = Join-Path $env:LOCALAPPDATA 'hamflx\huawei_pc_manager_bootstrap\cache'
        if (Test-Path -LiteralPath $cache -PathType Container) {
            $cutoff = (Get-Date).AddMinutes(-$WindowMinutes)
            $recent = @(Get-ChildItem -LiteralPath $cache -File -Filter '*.log' |
                Where-Object { $_.LastWriteTime -ge $cutoff } |
                Sort-Object LastWriteTime -Descending | Select-Object -First 10)
            foreach ($log in $recent) {
                $kind = if ($log.Name -like 'hijacking-PCManager-*') { 'PCManagerRuntime' }
                    elseif ($log.Name -like 'hijacking-*') { 'OtherRuntime' }
                    elseif ($log.Name -like 'app-*') { 'Bootstrap' }
                    else { 'Other' }
                # Read a bounded tail and discard all original text after classification.
                $text = (Get-Content -LiteralPath $log.FullName -Tail 200 -ErrorAction Stop) -join "`n"
                [pscustomobject]@{ Kind = $kind; ModifiedUtc = $log.LastWriteTimeUtc.ToString('o'); Signals = (Get-LogSignals $text) }
            }
        }
    })
    $report = [pscustomobject][ordered]@{
        SchemaVersion = 1
        ToolVersion = '2026-11-30.1'
        CollectedUtc = [DateTime]::UtcNow.ToString('o')
        Symptom = $ReportedSymptom
        Elevated = $isAdmin
        PowerShell = $PSVersionTable.PSVersion.ToString()
        Windows = [pscustomobject]@{
            Family = $(if ($build -ge 22000) { 'Windows 11 or later' } else { 'Windows 10 or earlier' })
            DisplayVersion = $displayVersion
            Build = $build
            Revision = $os.UBR
            Is64Bit = [Environment]::Is64BitOperatingSystem
        }
        Adapters = $adapters
        NetworkDrivers = $drivers
        BluetoothRadios = $bluetooth
        Services = $services
        Wireless = [pscustomobject]@{ Queries = [pscustomobject]$queryStatuses; Capabilities = $caps; AccessDeniedHint = $denied }
        Location = [pscustomobject]@{
            User = Read-ConsentValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location'
            Machine = Read-ConsentValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location'
            Scope = 'Consent entries only; not a complete per-app/policy permission verdict'
        }
        FirewallProfiles = $profiles
        Installation = [pscustomobject]@{
            InspectedDefaultDirectory = $inspectingDefaultDirectory
            ExecutableExists = (Test-Path -LiteralPath $exePath -PathType Leaf)
            ExecutableResourceVersion = $resourceVersion
            ProductVersionCandidates = $versionCandidates
            PatchExists = $patchExists
            PatchHash = $patchHash
            ExpectedTest1PatchHash = 'E01B8917958805A38A4EF492CA4231AA5A41E6B5B01401A3D9974C63B73019B5'
        }
        Runtime = [pscustomobject]@{
            ModuleObservation = $moduleObservation
            LogWindowMinutes = $WindowMinutes
            RecentPatchLogs = $logSummary
            LogScope = 'Current user bootstrap cache only; category counts, at most 10 files and 200 tail lines each; file mtime is not an event timestamp'
        }
        ProbeErrors = $probeErrors.ToArray()
        Privacy = 'No raw logs, SSIDs, IP/MAC addresses, account names, serials, QR payloads, paths or environment dump. Hardware model/driver, OS build, timestamps and capability states are included. No upload.'
        Findings = @()
    }
    $report.Findings = @(Get-ConnectionFindings $report)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($Destination))
    $jsonPath = Join-Path $Destination 'report.json'
    $textPath = Join-Path $Destination 'report.txt'
    if ((Test-Path -LiteralPath $jsonPath) -or (Test-Path -LiteralPath $textPath)) {
        throw 'Report files already exist. Choose a new OutputDirectory.'
    }
    $report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
    $lines = @(
        'Huawei PCManager connection diagnostics (read-only collection)'
        ('Collected UTC: ' + $report.CollectedUtc)
        ('Symptom: ' + $report.Symptom)
        ('Windows: ' + $report.Windows.Family + ', build ' + $build + ', ' + $displayVersion)
        ('Elevated: ' + $isAdmin)
        ('Runtime patch module observation: ' + $moduleObservation)
        ''
        'Findings (candidates, not a confirmed root cause):'
    )
    foreach ($finding in $report.Findings) { $lines += '[' + $finding.Level + '] ' + $finding.Code + ': ' + $finding.Message }
    $lines += @('', 'Detailed hardware/service/capability evidence: report.json', $report.Privacy)
    $lines | Set-Content -LiteralPath $textPath -Encoding UTF8
    Write-Host ('Reports saved to: ' + [IO.Path]::GetFullPath($Destination))
    Write-Host 'Review report.json and report.txt before sharing. Nothing was uploaded.'
}

if (-not $LibraryOnly) {
    if ($env:OS -ne 'Windows_NT') { throw 'This collector requires Windows 10/11 and Windows PowerShell 5.1 or PowerShell 7.' }
    Invoke-PCManagerDiagnostics -Destination $OutputDirectory -InstallDirectory $PCManagerDirectory -ReportedSymptom $Symptom -WindowMinutes $LastMinutes
}
