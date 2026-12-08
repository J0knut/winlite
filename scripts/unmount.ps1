param(
    [Parameter(Mandatory)][string]$WorkDir,   # та же рабочая папка, что у mount.ps1
    [string]$OutputIso,                       # куда сохранить готовый ISO
    [string]$Unattend,                        # autounattend.xml для корня ISO (необязательно)
    [switch]$Discard                          # выкинуть изменения и не собирать ISO
)

. "$PSScriptRoot\common.ps1"

$MountDir = Join-Path $WorkDir "MOUNT"
$FilesDir = Join-Path $WorkDir "FILES"
$work     = Join-Path $FilesDir "sources\work.wim"
$final    = Join-Path $FilesDir "sources\install.wim"

Unload-MountHives $MountDir

if ($Discard) {
    Dismount-WindowsImage -Path $MountDir -Discard | Out-Null
    Write-Host "Изменения отменены, образ демонтирован." -ForegroundColor Magenta
    return
}
if (-not $OutputIso) { throw "Не указан -OutputIso" }

# --- сохранение ---
Write-Host "Сохраняю и демонтирую образ..." -ForegroundColor Yellow
try { Dismount-WindowsImage -Path $MountDir -Save -ErrorAction Stop | Out-Null }
catch {
    Start-Sleep 5; Unload-MountHives $MountDir
    Dismount-WindowsImage -Path $MountDir -Save -ErrorAction Stop | Out-Null
}

# --- пережатие: после правок WIM распухает, экспорт в новый файл его ужимает ---
Write-Host "Собираю install.wim..." -ForegroundColor Yellow
Export-WindowsImage -SourceImagePath $work -SourceIndex 1 -DestinationImagePath $final -CompressionType max | Out-Null
Remove-Item $work -Force

# --- autounattend.xml в корень ISO ---
if ($Unattend -and (Test-Path $Unattend)) {
    Copy-Item $Unattend (Join-Path $FilesDir "autounattend.xml") -Force
    Write-Host "autounattend.xml добавлен." -ForegroundColor Green
}

# --- сборка ISO ---
$oscdimg = Find-Oscdimg
if (-not $oscdimg) { throw "oscdimg.exe не найден (нужен ADK, компонент Deployment Tools). Файлы образа лежат в $FilesDir" }
$oscDir = Split-Path $oscdimg

$etfs = Join-Path $FilesDir "boot\etfsboot.com"
$efi  = Join-Path $FilesDir "efi\microsoft\boot\efisys.bin"
if (-not (Test-Path $etfs)) { $etfs = Join-Path $oscDir "etfsboot.com" }
if (-not (Test-Path $efi))  { $efi  = Join-Path $oscDir "efisys.bin" }

New-Item -ItemType Directory -Path (Split-Path $OutputIso -Parent) -Force | Out-Null
if (Test-Path $OutputIso) { Remove-Item $OutputIso -Force }

Write-Host "Собираю ISO..." -ForegroundColor Yellow
$oscArgs = "-m -o -u2 -udfver102 -bootdata:2#p0,e,b`"$etfs`"#pEF,e,b`"$efi`" -lWINLITE `"$FilesDir`" `"$OutputIso`""
$p = Start-Process -FilePath $oscdimg -ArgumentList $oscArgs -NoNewWindow -Wait -PassThru
if ($p.ExitCode -ne 0) { throw "oscdimg завершился с кодом $($p.ExitCode). Файлы образа лежат в $FilesDir" }

Remove-Item $FilesDir -Recurse -Force
Write-Host "Готово: $OutputIso" -ForegroundColor Green
