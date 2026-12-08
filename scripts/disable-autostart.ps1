param([string]$MountDir = "C:\winlite\MOUNT")

$ErrorActionPreference = "Stop"

$DefaultHive = "JokoWinDefault"
$DefaultHivePath = "HKU\$DefaultHive"
$DefaultHiveFile = Join-Path $MountDir "Users\Default\NTUSER.DAT"

$SoftHive = "JokoWinSOFTWARE"
$SoftHivePath = "HKLM\$SoftHive"
$SoftHiveFile = Join-Path $MountDir "Windows\System32\config\SOFTWARE"

Write-Host "Монтирую хайвы (Default user + SOFTWARE)..." -ForegroundColor Cyan
reg load $DefaultHivePath $DefaultHiveFile | Out-Null
reg load $SoftHivePath $SoftHiveFile | Out-Null

try {
    $runKeyReg = "Registry::$DefaultHivePath\Software\Microsoft\Windows\CurrentVersion\Run"

    # --- OneDrive: проверяем через Get-ItemProperty, а не reg query ---
    foreach ($val in @("OneDriveSetup", "OneDrive")) {
        $existing = Get-ItemProperty -Path $runKeyReg -Name $val -ErrorAction SilentlyContinue
        if ($existing) {
            Write-Host "  Удаляю автозапуск: $val" -ForegroundColor Green
            Remove-ItemProperty -Path $runKeyReg -Name $val -Force
        } else {
            Write-Host "  [пропуск] не найдено: $val" -ForegroundColor DarkGray
        }
    }

    # --- Edge Startup Boost: берём реальные имена значений через Property, не парсим текст ---
    $runItem = Get-Item -Path $runKeyReg -ErrorAction SilentlyContinue
    if ($runItem) {
        $edgeValues = $runItem.Property | Where-Object { $_ -match "^MicrosoftEdgeAutoLaunch_" }
        foreach ($name in $edgeValues) {
            Write-Host "  Удаляю автозапуск: $name" -ForegroundColor Green
            Remove-ItemProperty -Path $runKeyReg -Name $name -Force
        }
        if (-not $edgeValues) {
            Write-Host "  [пропуск] MicrosoftEdgeAutoLaunch_* не найдено" -ForegroundColor DarkGray
        }
    }

    # --- Политики, чтобы ничего из этого не возродилось само ---
    reg add "$SoftHivePath\Policies\Microsoft\Windows\OneDrive" /v DisableFileSyncNGSC /t REG_DWORD /d 1 /f | Out-Null
    reg add "$SoftHivePath\Policies\Microsoft\Edge" /v StartupBoostEnabled /t REG_DWORD /d 0 /f | Out-Null

    Write-Host "  Политики применены (OneDrive sync off, Edge Startup Boost off)." -ForegroundColor Green
}
finally {
    Write-Host "Выгружаю хайвы..." -ForegroundColor Cyan

    $existing = $null
    $runItem = $null

    [gc]::Collect()
    [gc]::WaitForPendingFinalizers()
    [gc]::Collect()

    reg unload $DefaultHivePath | Out-Null
    reg unload $SoftHivePath | Out-Null
}

Write-Host "`nГотово." -ForegroundColor Green