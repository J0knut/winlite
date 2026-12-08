param([string]$MountDir = "C:\winlite\MOUNT")

$SysHive = "HKLM\WINLITE_SYS"
$DefHive = "HKU\WINLITE_DEFAULT"
$Key     = "$SysHive\ControlSet001\Control\FeatureManagement\Overrides\8\1694661260"

reg load $SysHive (Join-Path $MountDir "Windows\System32\config\SYSTEM") | Out-Null
reg load $DefHive (Join-Path $MountDir "Users\Default\NTUSER.DAT") | Out-Null

try {
    # --- SearchWebView2 off ---
    foreach ($v in @{ EnabledState = 1; EnabledStateOptions = 0; Variant = 0; VariantPayload = 0; VariantPayloadKind = 0 }.GetEnumerator()) {
        reg add $Key /v $v.Key /t REG_DWORD /d $v.Value /f | Out-Null
        Write-Host "  $($v.Key) = $($v.Value)" -ForegroundColor Green
    }

    # --- Поиск в Пуске (Win) off ---
    reg add "$DefHive\Software\Policies\Microsoft\Windows\Explorer" /v DisableSearchBoxSuggestions /t REG_DWORD /d 1 /f | Out-Null
    Write-Host "  DisableSearchBoxSuggestions = 1" -ForegroundColor Green
}
finally {
    [gc]::Collect()
    [gc]::WaitForPendingFinalizers()
    reg unload $SysHive | Out-Null
    reg unload $DefHive | Out-Null
}

Write-Host "Готово." -ForegroundColor Green