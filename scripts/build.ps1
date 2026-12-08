#Requires -RunAsAdministrator
param([int]$Index = 0)   # номер редакции; 0 = спросить (если редакций несколько)

$Root     = Split-Path $PSScriptRoot -Parent
$MountDir = Join-Path $Root "iso\MOUNT"
$Unattend = Join-Path $Root "autounattend.xml"

# --- проверки до начала, чтобы не упасть через полчаса ---
$isos = @(Get-ChildItem (Join-Path $Root "iso") -Filter *.iso -File)
if ($isos.Count -ne 1) { Write-Host "В папке iso должен быть ровно один .iso (сейчас: $($isos.Count))" -ForegroundColor Red; return }
$osc = "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"
if (-not (Get-Command oscdimg.exe -ErrorAction SilentlyContinue) -and -not (Test-Path $osc)) {
    Write-Host "oscdimg.exe не найден: установите ADK (компонент Deployment Tools)" -ForegroundColor Red; return
}
if (Test-Path $Unattend) {
    try { [xml](Get-Content $Unattend -Raw -Encoding UTF8) | Out-Null }
    catch { Write-Host "autounattend.xml битый: $($_.Exception.Message)" -ForegroundColor Red; return }
}

# --- 1. монтирование ---
try { & "$PSScriptRoot\mount.ps1" -Root $Root -Index $Index }
catch { Write-Host "Монтирование не удалось: $($_.Exception.Message)" -ForegroundColor Red; return }

# --- 2. все остальные скрипты из папки, по алфавиту ---
$skip  = @("build.ps1", "mount.ps1", "unmount.ps1")
$steps = Get-ChildItem $PSScriptRoot -Filter *.ps1 -File | Where-Object { $skip -notcontains $_.Name } | Sort-Object Name
$failed = @()
foreach ($s in $steps) {
    Write-Host "`n=== $($s.Name) ===" -ForegroundColor Cyan
    try {
        if ((Get-Command $s.FullName).Parameters.ContainsKey("MountDir")) { & $s.FullName -MountDir $MountDir }
        else { & $s.FullName }
    }
    catch {
        Write-Host "ОШИБКА: $($_.Exception.Message)" -ForegroundColor Red
        $failed += $s.Name
    }
}

# --- 3. сохранение и сборка ISO ---
Write-Host ""
try { & "$PSScriptRoot\unmount.ps1" -Root $Root }
catch { Write-Host "Сборка не удалась: $($_.Exception.Message)" -ForegroundColor Red; return }

if ($failed) { Write-Host "`nСкрипты с ошибками: $($failed -join ', ')" -ForegroundColor Red }
