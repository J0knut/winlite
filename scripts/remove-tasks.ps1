param([string]$MountDir = "C:\winlite\MOUNT")

$ScriptsDir = Join-Path $MountDir "Windows\Setup\Scripts"
New-Item -ItemType Directory -Path $ScriptsDir -Force | Out-Null

# убираем остатки прошлой версии
Remove-Item (Join-Path $ScriptsDir "winlite-cxh.cmd") -Force -ErrorAction SilentlyContinue

$inner = @'
$folders = @(
    "WindowsAI",
    "WindowsUpdate",
    "UsageAndQualityInsights",
    "UpdateOrchestrator",
    "Location",
    "CloudRestore",
    "AppListBackup"
)

$svc = New-Object -ComObject Schedule.Service
$svc.Connect()

function Remove-TaskFolder($path) {
    try { $fo = $svc.GetFolder($path) } catch { return }
    foreach ($sub in @($fo.GetFolders(0))) { Remove-TaskFolder $sub.Path }
    foreach ($t in @($fo.GetTasks(1))) { try { $fo.DeleteTask($t.Name, 0) } catch {} }
    try { $svc.GetFolder((Split-Path $path)).DeleteFolder((Split-Path $path -Leaf), 0) } catch {}
}
foreach ($f in $folders) { Remove-TaskFolder "\Microsoft\Windows\$f" }
'@
Set-Content -Path (Join-Path $ScriptsDir "winlite-tasks.ps1") -Value $inner -Encoding ASCII

$cmd  = Join-Path $ScriptsDir "SetupComplete.cmd"
$line = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%WINDIR%\Setup\Scripts\winlite-tasks.ps1"'
if (-not (Test-Path $cmd) -or -not (Select-String -Path $cmd -SimpleMatch $line -Quiet)) {
    Add-Content -Path $cmd -Value $line -Encoding ASCII
}

Write-Host "Готово." -ForegroundColor Green