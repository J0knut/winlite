#Requires -RunAsAdministrator
function Set-Reg($Path, $Name, $Value) {
    if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
    $type = if ($Value -is [string]) { 'String' } else { 'DWord' }
    New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $type -Force | Out-Null
}

# 1. Remove whitelist from previous scripts, restore default firewall
Remove-NetFirewallRule -PolicyStore localhost -All -ErrorAction SilentlyContinue
Set-NetFirewallProfile -PolicyStore localhost -Profile Domain,Private,Public -Enabled NotConfigured `
  -DefaultInboundAction NotConfigured -DefaultOutboundAction NotConfigured `
  -AllowLocalFirewallRules NotConfigured -LogBlocked NotConfigured -ErrorAction SilentlyContinue
netsh advfirewall reset | Out-Null

# 2. Point Windows Update at a non-existent local WSUS server
$wu = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
Set-Reg $wu 'WUServer' 'http://127.0.0.1:8530'
Set-Reg $wu 'WUStatusServer' 'http://127.0.0.1:8530'
Set-Reg $wu 'DoNotConnectToWindowsUpdateInternetLocations' 1
Set-Reg $wu 'ExcludeWUDriversInQualityUpdate' 1
'Feature','Quality','Driver','Other' | ForEach-Object { Set-Reg $wu "SetPolicyDrivenUpdateSourceFor${_}Updates" 1 }
Set-Reg "$wu\AU" 'UseUpdateClassPolicySource' 1
Set-Reg "$wu\AU" 'UseWUServer' 1
Set-Reg "$wu\AU" 'NoAutoUpdate' 1

# 3. Store auto-install, suggested apps, drivers, P2P delivery
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore' 'AutoDownload' 2
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1
Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' 'SearchOrderConfig' 0
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata' 'PreventDeviceMetadataFromNetwork' 1
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 99
# Defender signatures: delete this line if you want them
Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Signature Updates' 'FallbackOrder' 'FileShares'

# 4. Silent app installs: current user and all new users
reg load HKU\DefUser "$env:SystemDrive\Users\Default\NTUSER.DAT" 2>$null | Out-Null
foreach ($root in 'HKCU:', 'Registry::HKEY_USERS\DefUser') {
    if (-not (Test-Path $root)) { continue }
    $cdm = "$root\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
    'ContentDeliveryAllowed','SilentInstalledAppsEnabled','OemPreInstalledAppsEnabled','PreInstalledAppsEnabled',
    'PreInstalledAppsEverEnabled','SubscribedContentEnabled','FeatureManagementEnabled' | ForEach-Object { Set-Reg $cdm $_ 0 }
}
[gc]::Collect()
reg unload HKU\DefUser 2>$null | Out-Null

# 5. Block network for Windows, Edge and OneDrive updaters
$block = @(
  "$env:SystemRoot\System32\MoUsoCoreWorker.exe"
  "$env:SystemRoot\System32\UsoClient.exe"
  "$env:SystemRoot\System32\WaaSMedicAgent.exe"
  "$env:SystemRoot\System32\SIHClient.exe"
  "$env:SystemRoot\System32\CompatTelRunner.exe"
  "$env:SystemRoot\System32\OneDriveSetup.exe"
  "$env:SystemRoot\SysWOW64\OneDriveSetup.exe"
  "$env:LOCALAPPDATA\Microsoft\OneDrive\OneDriveStandaloneUpdater.exe"
  "$env:ProgramFiles\Microsoft Update Health Tools\uhssvc.exe"
  "${env:ProgramFiles(x86)}\Microsoft\EdgeUpdate\MicrosoftEdgeUpdate.exe"
  "$env:ProgramFiles\Microsoft\EdgeUpdate\MicrosoftEdgeUpdate.exe"
)
Remove-NetFirewallRule -Group 'NoWinDownloads' -ErrorAction SilentlyContinue
foreach ($exe in $block) {
    New-NetFirewallRule -Group 'NoWinDownloads' -DisplayName "Block $(Split-Path $exe -Leaf)" `
      -Direction Outbound -Action Block -Program $exe | Out-Null
}

# 6. Delete what was already downloaded
Stop-Service wuauserv, bits -Force -ErrorAction SilentlyContinue
Remove-Item "$env:SystemRoot\SoftwareDistribution\Download\*" -Recurse -Force -ErrorAction SilentlyContinue
if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) {
    Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue
}
Write-Host 'Done. Reboot the PC.' -ForegroundColor Green