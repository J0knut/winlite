#Requires -RunAsAdministrator
param(
    [string]$IsoPath,     # исходный ISO; пусто = единственный .iso из папки iso\
    [string]$OutputIso,   # куда сохранить готовый; пусто = output\<имя>-winlite.iso
    [int]$Index = 0,      # номер редакции; 0 = спросить (если редакций несколько)
    [string]$Payload,     # папка с installer.exe и apps.json (её готовит patcher)
    [string]$LogFile      # лог, который читает patcher
)

# ================== ШАГИ ОБРАБОТКИ ОБРАЗА ==================
# Новый шаг = файл в scripts\ + строка здесь. Порядок строк = порядок запуска.
# Скрипт получает те параметры из этого набора, которые сам объявил в param():
#   -MountDir  смонтированный образ
#   -Root      корень проекта
#   -Payload   папка от patcher (installer.exe, apps.json)
$Steps = @(
    "clear-start-pins.ps1"
    "default-wallpaper.ps1"
    "disable-autostart.ps1"
    "disable-search-webview.ps1"
    "disable-services.ps1"
    "remove-appx.ps1"
    "remove-store-search.ps1"
    "remove-edge-onedrive.ps1"
    "remove-resume.ps1"
    "remove-tasks.ps1"
    "user-defaults.ps1"
    "policies.ps1"
    "copy-installer.ps1"
)
# ===========================================================

. "$PSScriptRoot\common.ps1"

$Root     = Split-Path $PSScriptRoot -Parent
$WorkDir  = Join-Path $Root "iso"
$MountDir = Join-Path $WorkDir "MOUNT"
$Unattend = Join-Path $Root "autounattend.xml"

if ($LogFile) { Start-Transcript -Path $LogFile -Force | Out-Null }
$code = 0
try {
    # --- пути ---
    if (-not $IsoPath) {
        $isos = @(Get-ChildItem $WorkDir -Filter *.iso -File)
        if ($isos.Count -ne 1) { throw "Укажи -IsoPath или положи в папку iso ровно один .iso (сейчас: $($isos.Count))" }
        $IsoPath = $isos[0].FullName
    }
    $IsoPath = (Resolve-Path $IsoPath -ErrorAction Stop).Path
    if (-not $OutputIso) {
        $OutputIso = Join-Path $Root "output\$([IO.Path]::GetFileNameWithoutExtension($IsoPath))-winlite.iso"
    }
    $OutputIso = [IO.Path]::GetFullPath($OutputIso)
    if ($OutputIso -eq $IsoPath) { throw "Готовый ISO нельзя сохранять поверх исходного" }

    # --- проверки до начала, чтобы не упасть через полчаса ---
    $missing = @($Steps | Where-Object { -not (Test-Path (Join-Path $PSScriptRoot $_)) })
    if ($missing) { throw "Нет скриптов из списка шагов: $($missing -join ', ')" }
    if (-not (Find-Oscdimg)) { throw "oscdimg.exe не найден: установите ADK (компонент Deployment Tools)" }
    if (Test-Path $Unattend) {
        try { [xml](Get-Content $Unattend -Raw -Encoding UTF8) | Out-Null }
        catch { throw "autounattend.xml битый: $($_.Exception.Message)" }
    }

    Write-Host "Исходный ISO: $IsoPath" -ForegroundColor Cyan
    Write-Host "Готовый ISO:  $OutputIso" -ForegroundColor Cyan

    # --- 1. монтирование ---
    & "$PSScriptRoot\mount.ps1" -IsoPath $IsoPath -WorkDir $WorkDir -Index $Index

    # --- 2. шаги из списка ---
    $ctx = @{ MountDir = $MountDir; Root = $Root; Payload = $Payload }
    $failed = @()
    foreach ($name in $Steps) {
        $path = Join-Path $PSScriptRoot $name
        Write-Host "`n=== $name ===" -ForegroundColor Cyan
        try {
            $declared = (Get-Command $path).Parameters
            $stepArgs = @{}
            foreach ($k in $ctx.Keys) {
                if ($declared.ContainsKey($k) -and $ctx[$k]) { $stepArgs[$k] = $ctx[$k] }
            }
            & $path @stepArgs
        }
        catch {
            Write-Host "ОШИБКА: $($_.Exception.Message)" -ForegroundColor Red
            $failed += $name
        }
    }

    # --- 3. сохранение и сборка ISO ---
    Write-Host ""
    & "$PSScriptRoot\unmount.ps1" -WorkDir $WorkDir -OutputIso $OutputIso -Unattend $Unattend

    if ($failed) {
        Write-Host "`nСкрипты с ошибками: $($failed -join ', ')" -ForegroundColor Red
        $code = 2
    }
}
catch {
    Write-Host "`nСБОРКА ПРЕРВАНА: $($_.Exception.Message)" -ForegroundColor Red
    $code = 1
}
finally {
    if ($LogFile) { Stop-Transcript | Out-Null }
}
exit $code
