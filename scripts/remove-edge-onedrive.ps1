param([string]$MountDir = "C:\winlite\MOUNT")

$ErrorActionPreference = "SilentlyContinue"

# --- Edge: сам браузер + обновлятор ---
$edgePaths = @(
    "$MountDir\Program Files (x86)\Microsoft\Edge",
    "$MountDir\Program Files (x86)\Microsoft\EdgeUpdate",
    "$MountDir\Windows\System32\Tasks\MicrosoftEdgeUpdateTaskMachineCore",
    "$MountDir\Windows\System32\Tasks\MicrosoftEdgeUpdateTaskMachineUA"
)
foreach ($p in $edgePaths) {
    if (Test-Path $p) {
        Write-Host "Удаляю: $p" -ForegroundColor Green
        Remove-Item -Path $p -Recurse -Force
    }
}

# --- OneDrive: только сам инсталлятор-автозапуск, не трогая WinSxS ---
$oneDrivePaths = @(
    "$MountDir\Windows\System32\OneDriveSetup.exe",
    "$MountDir\Windows\SysWOW64\OneDriveSetup.exe"
)
foreach ($p in $oneDrivePaths) {
    if (Test-Path $p) {
        Write-Host "Удаляю: $p" -ForegroundColor Green
        Remove-Item -Path $p -Force
    }
}

Write-Host "`nГотово." -ForegroundColor Green