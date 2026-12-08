param([string]$MountDir = "C:\winlite\MOUNT")

$HiveName = "OFF_SOFT"
$Json = '{"applyOnce":true,"pinnedList":[]}'

reg load "HKLM\$HiveName" (Join-Path $MountDir "Windows\System32\config\SOFTWARE") | Out-Null

try {
    $k = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey("$HiveName\Policies\Microsoft\Windows\Explorer")
    $k.SetValue("ConfigureStartPins", 1, [Microsoft.Win32.RegistryValueKind]::DWord)
    $k.SetValue("ConfigureStartPinsJSON", $Json, [Microsoft.Win32.RegistryValueKind]::ExpandString)
    $k.Close()
    Write-Host "  ConfigureStartPins = 1" -ForegroundColor Green
    Write-Host "  ConfigureStartPinsJSON = $Json" -ForegroundColor Green
}
finally {
    [gc]::Collect()
    [gc]::WaitForPendingFinalizers()
    reg unload "HKLM\$HiveName" | Out-Null
}

Write-Host "Готово: закрепы в Пуске очистятся один раз при первом входе." -ForegroundColor Green