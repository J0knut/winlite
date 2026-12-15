param([string]$MountDir = "C:\winlite\MOUNT")

$SysHive = "HKLM\WINLITE_SYS"
$Key     = "$SysHive\ControlSet001\Control\FeatureManagement\Overrides\8\1694661260"

reg load $SysHive (Join-Path $MountDir "Windows\System32\config\SYSTEM") | Out-Null

try {
    # --- SearchWebView2 off ---
    foreach ($v in @{ EnabledState = 1; EnabledStateOptions = 0; Variant = 0; VariantPayload = 0; VariantPayloadKind = 0 }.GetEnumerator()) {
        reg add $Key /v $v.Key /t REG_DWORD /d $v.Value /f | Out-Null
        Write-Host "  $($v.Key) = $($v.Value)" -ForegroundColor Green
    }
}
finally {
    [gc]::Collect()
    [gc]::WaitForPendingFinalizers()
    reg unload $SysHive | Out-Null
}

Write-Host "Готово." -ForegroundColor Green