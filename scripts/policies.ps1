param([Parameter(Mandatory)][string]$MountDir)

# Политики компьютера (HKLM\SOFTWARE\...). Путь пишется без "HKLM\SOFTWARE\".
# Новая политика = новая строка: @("раздел", "параметр", значение)
$values = @(
    # Windows Security > Notifications > Hide all notifications
    @("Policies\Microsoft\Windows Defender Security Center\Systray", "HideSystray", 1, "REG_DWORD"),
    @("Policies\Microsoft\Windows Defender\Signature Updates", "FallbackOrder", "MMPC", "REG_SZ"),
    @("Policies\Microsoft\Windows Defender\Spynet", "SpynetReporting", 2, "REG_DWORD"),
    @("Policies\Microsoft\Windows Defender\Spynet", "SubmitSamplesConsent", 1, "REG_DWORD"),
    @("Policies\Microsoft\Windows Defender\Features", "DisableCoreService1DSTelemetry", 1, "REG_DWORD"),
    @("Policies\Microsoft\Windows Defender\Features", "DisableCoreServiceECSIntegration", 1, "REG_DWORD"),
    @("Policies\Microsoft\Windows\Windows Search", "EnableDynamicContentInWSB", 0, "REG_DWORD"),
    @("Policies\Microsoft\Windows\Windows Search", "DisableWebSearch", 1, "REG_DWORD"),
    @("Policies\Microsoft\Windows\Windows Search", "ConnectedSearchUseWeb", 0, "REG_DWORD"),
    @("Policies\Microsoft\Windows\WindowsUpdate", "SetUpdateNotificationLevel", 1, "REG_DWORD"),
    @("Policies\Microsoft\Windows\WindowsUpdate", "UpdateNotificationLevel", 2, "REG_DWORD"),
    @("Policies\Microsoft\Windows\AppPrivacy", "LetAppsRunInBackground_ForceDenyTheseApps", "Microsoft.WindowsStore_8wekyb3d8bbwe", "REG_MULTI_SZ")
)

$hive = "HKLM\OFF_SOFT_POL"
reg load $hive (Join-Path $MountDir "Windows\System32\config\SOFTWARE") | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Не удалось загрузить куст SOFTWARE" }

try {
    foreach ($v in $values) {
        reg add "$hive\$($v[0])" /v $v[1] /t $v[3] /d $v[2] /f | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Host "  $($v[0]) : $($v[1]) = $($v[2])" -ForegroundColor Green }
        else { Write-Host "  ОШИБКА: $($v[0]) : $($v[1])" -ForegroundColor Red }
    }
}
finally {
    [gc]::Collect(); [gc]::WaitForPendingFinalizers(); Start-Sleep 1
    reg unload $hive | Out-Null
}