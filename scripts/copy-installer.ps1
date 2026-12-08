param(
    [Parameter(Mandatory)][string]$MountDir,
    [string]$Payload      # папка от patcher: installer.exe и (если выбран перенос) apps.json
)

if (-not $Payload -or -not (Test-Path $Payload)) {
    Write-Host "Папка с installer не передана, пропускаю." -ForegroundColor DarkGray
    return
}

$exe  = Join-Path $Payload "installer.exe"
$json = Join-Path $Payload "apps.json"

if (Test-Path $exe) {
    $desktop = Join-Path $MountDir "Users\Public\Desktop"
    New-Item -ItemType Directory -Path $desktop -Force | Out-Null
    Copy-Item $exe (Join-Path $desktop "Installer.exe") -Force
    Write-Host "Installer.exe -> рабочий стол всех пользователей" -ForegroundColor Green
} else {
    Write-Host "В $Payload нет installer.exe" -ForegroundColor Yellow
}

if (Test-Path $json) {
    $dst = Join-Path $MountDir "ProgramData\WinLite"
    New-Item -ItemType Directory -Path $dst -Force | Out-Null
    Copy-Item $json (Join-Path $dst "apps.json") -Force
    Write-Host "apps.json -> C:\ProgramData\WinLite\apps.json" -ForegroundColor Green
} else {
    Write-Host "Список приложений не переносится." -ForegroundColor DarkGray
}
