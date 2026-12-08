param(
    [Parameter(Mandatory)][string]$IsoPath,   # исходный ISO
    [Parameter(Mandatory)][string]$WorkDir,   # рабочая папка: внутри будут MOUNT и FILES
    [int]$Index = 0                           # номер редакции; 0 = спросить
)

. "$PSScriptRoot\common.ps1"

$MountDir = Join-Path $WorkDir "MOUNT"
$FilesDir = Join-Path $WorkDir "FILES"
Write-Host "ISO: $IsoPath" -ForegroundColor Cyan

# --- хвосты прошлого запуска ---
New-Item -ItemType Directory -Path $MountDir -Force | Out-Null
Unload-MountHives $MountDir
$old = Get-WindowsImage -Mounted | Where-Object { $_.Path.TrimEnd('\') -eq $MountDir.TrimEnd('\') }
if ($old) {
    Write-Host "Отменяю старое монтирование..." -ForegroundColor DarkYellow
    Dismount-WindowsImage -Path $MountDir -Discard | Out-Null
}
Clear-WindowsCorruptMountPoint | Out-Null
Get-ChildItem $MountDir -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
if (Test-Path $FilesDir) { Remove-Item $FilesDir -Recurse -Force }

# --- распаковка ISO в FILES ---
Write-Host "Копирую содержимое ISO..." -ForegroundColor Yellow
$wasAttached = (Get-DiskImage -ImagePath $IsoPath).Attached
if (-not $wasAttached) { Mount-DiskImage -ImagePath $IsoPath | Out-Null }
try {
    $letter = $null
    for ($i = 0; $i -lt 10 -and -not $letter; $i++) {
        $letter = (Get-DiskImage -ImagePath $IsoPath | Get-Volume).DriveLetter
        if (-not $letter) { Start-Sleep 1 }
    }
    if (-not $letter) { throw "Не удалось получить букву диска смонтированного ISO" }
    robocopy "$($letter):\." $FilesDir /E /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy завершился с кодом $LASTEXITCODE" }
}
finally {
    if (-not $wasAttached) { Dismount-DiskImage -ImagePath $IsoPath | Out-Null }
}
attrib -r "$FilesDir\*" /s /d

# --- выбор редакции ---
$src = Join-Path $FilesDir "sources\install.wim"
if (-not (Test-Path $src)) { $src = Join-Path $FilesDir "sources\install.esd" }
if (-not (Test-Path $src)) { throw "В ISO нет sources\install.wim или install.esd" }

$images = @(Get-WindowsImage -ImagePath $src)
$images | Format-Table ImageIndex, ImageName -AutoSize | Out-Host
if ($Index -eq 0) {
    if ($images.Count -eq 1) { $Index = 1 } else { $Index = [int](Read-Host "Номер редакции") }
}
$chosen = $images | Where-Object ImageIndex -eq $Index
if (-not $chosen) { throw "В образе нет редакции с номером $Index" }
Write-Host "Редакция: $($chosen.ImageName)" -ForegroundColor Cyan

# --- в образе остаётся только выбранная редакция (ESD тоже превращается в WIM) ---
$work = Join-Path $FilesDir "sources\work.wim"
Write-Host "Экспортирую редакцию в work.wim..." -ForegroundColor Yellow
Export-WindowsImage -SourceImagePath $src -SourceIndex $Index -DestinationImagePath $work -CompressionType max | Out-Null
Remove-Item $src -Force

Write-Host "Монтирую в $MountDir ..." -ForegroundColor Yellow
Mount-WindowsImage -ImagePath $work -Index 1 -Path $MountDir | Out-Null
Write-Host "Смонтировано." -ForegroundColor Green
