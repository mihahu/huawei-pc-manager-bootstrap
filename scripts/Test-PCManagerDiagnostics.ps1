#requires -Version 5.1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Collect-PCManagerDiagnostics.ps1') -LibraryOnly

function Assert-Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

$caps = @(ConvertFrom-WirelessCapabilities @'
Interface name: SECRET-SSID
Interface GUID: SECRET-GUID
Wi-Fi Direct Device : Supported
Wi-Fi Direct GO : Not Supported
Wi-Fi Direct Client : Supported
Wi-Fi Direct GO on 5 GHz : Not Supported
Wi-Fi Direct GO ports count : 1
Hosted network supported : No
'@)
Assert-Check ($caps.Count -eq 3) 'Capability parser must ignore SSID, GUID and legacy hosted-network status.'
Assert-Check ($caps[1].Support -eq 'NotSupported') 'Negative support must not be parsed as support.'
Assert-Check (($caps | ConvertTo-Json) -notmatch 'SECRET|Hosted') 'Raw netsh identifiers must not enter the report.'

$zh = [char]0x652F + [string][char]0x6301
$notZh = [string][char]0x4E0D + $zh
$deviceZh = [string][char]0x8BBE + [char]0x5907
$clientZh = [string][char]0x5BA2 + [char]0x6237 + [char]0x7AEF
$zhCaps = @(ConvertFrom-WirelessCapabilities ("Wi-Fi Direct ${deviceZh}: $zh`nWi-Fi Direct ${clientZh}: $notZh"))
Assert-Check ($zhCaps.Count -eq 2 -and $zhCaps[1].Support -eq 'NotSupported') 'Chinese capability output must be supported.'
Assert-Check ((Get-SupportState 'Inconnu') -eq 'Unknown') 'Unknown language must stay unknown.'
Assert-Check (@(ConvertFrom-WirelessCapabilities '').Count -eq 0) 'An empty query must not fabricate capabilities.'

$signals = Get-LogSignals 'token=SECRET-TOKEN account=SECRET-ACCOUNT MAC=AA:BB:CC:DD:EE:FF serial=SECRET-SERIAL Runtime patch startup: Version hooks installed ERROR_ACCESS_DENIED'
$signalJson = $signals | ConvertTo-Json
Assert-Check ($signals.HooksInstalled -eq 1 -and $signals.AccessDenied -eq 1) 'Log classification must preserve useful evidence.'
Assert-Check ($signalJson -notmatch 'SECRET|AA:BB|token=|account=|serial=') 'Log output must retain no original content.'

$report = [pscustomobject]@{
    Symptom = 'BluetoothCollaborationWorksQrFails'
    Windows = [pscustomobject]@{ Build = 19045 }
    Services = @(
        [pscustomobject]@{ Name = 'WlanSvc'; State = 'Running' },
        [pscustomobject]@{ Name = 'bthserv'; State = 'Stopped' },
        [pscustomobject]@{ Name = 'HMSCoreService'; State = 'Unknown' }
    )
    Adapters = @([pscustomobject]@{ Model = 'Test adapter'; WirelessCandidate = $true; Enabled = $false; DeviceErrorCode = 0 })
    Wireless = [pscustomobject]@{ Capabilities = $caps; AccessDeniedHint = $false }
    Location = [pscustomobject]@{ User = 'Unknown'; Machine = 'Unknown' }
    Installation = [pscustomobject]@{ PatchExists = $true; PatchHash = 'expected'; ExpectedTest1PatchHash = 'expected' }
    Runtime = [pscustomobject]@{ ModuleObservation = 'NoRunningProcess' }
}
$findings = @(Get-ConnectionFindings $report)
Assert-Check ('QR_PATH_DIFFERENCE' -in $findings.Code) 'Real collaboration via Bluetooth discovery requires a QR-path distinction.'
Assert-Check ('WIN10_NOT_A_ROOT_CAUSE' -in $findings.Code) 'Windows 10 must not be diagnosed as inherently unsupported.'
Assert-Check ('BTHSERV_NOT_RUNNING' -in $findings.Code) 'Stopped Bluetooth service needs a candidate finding.'
Assert-Check ('PATCH_LOAD_UNCONFIRMED' -in $findings.Code) 'A correct file hash must not imply current runtime loading.'
Assert-Check ('WIRELESS_ADAPTER_DISABLED' -in $findings.Code) 'A disabled wireless candidate should be reported.'
Assert-Check ('NETWORK_DEVICE_ERROR' -notin $findings.Code) 'A healthy device must not be marked as a device error.'
Assert-Check ('HMSCORESERVICE_MISSING' -notin $findings.Code) 'A failed service query must not be treated as a missing installation.'

$report.Symptom = 'BluetoothOnly'
$report.Wireless.Capabilities = @()
$report.Services = @()
$findings = @(Get-ConnectionFindings $report)
Assert-Check ('BLUETOOTH_SCOPE_UNKNOWN' -in $findings.Code) 'Bluetooth pairing and actual collaboration must be distinguished.'
Assert-Check ('WIFI_DIRECT_UNKNOWN' -in $findings.Code) 'No parsed Wi-Fi evidence must stay unknown.'
Assert-Check ('WIFI_DIRECT_ROLE_LIMIT' -notin $findings.Code) 'No Wi-Fi evidence must not be reported as unsupported.'
Write-Host 'PASS: capability languages, unknown states, privacy canaries, service failures and connection-path distinctions.'
