param([string]$MountDir = "C:\winlite\MOUNT")

$Hive = "HKU\WINLITE_DEFAULT"
reg load $Hive (Join-Path $MountDir "Users\Default\NTUSER.DAT") | Out-Null

try {
    # Spotlight на рабочем столе — запрет политикой
    reg add "$Hive\Software\Policies\Microsoft\Windows\CloudContent" /v DisableSpotlightCollectionOnDesktop /t REG_DWORD /d 1 /f | Out-Null

    # Тип фона: картинка (0), а не Spotlight
    reg add "$Hive\Software\Microsoft\Windows\CurrentVersion\Explorer\Wallpapers" /v BackgroundType /t REG_DWORD /d 0 /f | Out-Null

    # Стандартные обои Windows 11
    reg add "$Hive\Control Panel\Desktop" /v Wallpaper /t REG_SZ /d "C:\Windows\Web\Wallpaper\Windows\img0.jpg" /f | Out-Null

    # Прячем значок "Learn about this picture"
    reg add "$Hive\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel" /v "{2cc5ca98-6485-489a-920e-b3e88a6ccce3}" /t REG_DWORD /d 1 /f | Out-Null

    Write-Host "  Spotlight off, обои img0.jpg, значок скрыт." -ForegroundColor Green
}
finally {
    [gc]::Collect()
    [gc]::WaitForPendingFinalizers()
    reg unload $Hive | Out-Null
}