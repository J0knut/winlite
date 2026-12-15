param([Parameter(Mandatory)][string]$MountDir)

# Настройки профиля по умолчанию (то, что на живой системе лежит в HKCU).
# Путь пишется без "HKCU\". Применяется ко всем новым пользователям.
$values = @(
    @("System\GameConfigStore", "GameDVR_Enabled", 0),
    @("Software\Microsoft\Windows\CurrentVersion\GameDVR", "AppCaptureEnabled", 0),
    @("Software\Policies\Microsoft\Windows\Explorer", "DisableSearchBoxSuggestions", 1)
)

$hive = "HKLM\OFF_DEFUSER"
reg load $hive (Join-Path $MountDir "Users\Default\NTUSER.DAT") | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Не удалось загрузить Users\Default\NTUSER.DAT" }

try {
    foreach ($v in $values) {
        reg add "$hive\$($v[0])" /v $v[1] /t REG_DWORD /d $v[2] /f | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Host "  $($v[0]) : $($v[1]) = $($v[2])" -ForegroundColor Green }
        else { Write-Host "  ОШИБКА: $($v[0]) : $($v[1])" -ForegroundColor Red }
    }
}
finally {
    [gc]::Collect(); [gc]::WaitForPendingFinalizers(); Start-Sleep 1
    reg unload $hive | Out-Null
}