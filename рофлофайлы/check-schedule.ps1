param([string]$MountDir = "C:\winlite\MOUNT")

$TasksRoot = Join-Path $MountDir "Windows\System32\Tasks"

Write-Host "Проверяю путь: $TasksRoot" -ForegroundColor Cyan
Write-Host "Существует: $(Test-Path $TasksRoot)" -ForegroundColor Cyan

cmd /c dir /s /b /a-d "$TasksRoot" 2>&1 | ForEach-Object {
    $_ -replace [regex]::Escape($TasksRoot), ""
}