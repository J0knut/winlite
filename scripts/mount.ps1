param(
    [string]$Root = (Split-Path $PSScriptRoot -Parent),
    [int]$Index = 0      # номер редакции в install.wim; 0 = спросить
)

function Unload-MountHives([string]$MountDir) {
    # выгружает все хайвы, чьи файлы лежат внутри MOUNT (остатки упавших скриптов)
    $tail = $MountDir.Substring(2).TrimEnd('\') + '\'
    $hl = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\hivelist'
    foreach ($p in $hl.PSObject.Properties) {
        if ($p.Name -like '\REGISTRY\*' -and $p.Value -is [string] -and
            $p.Value.IndexOf($tail, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $key = $p.Name -replace '^\\REGISTRY\\MACHINE\\', 'HKLM\' -replace '^\\REGISTRY\\USER\\', 'HKU\'
            [gc]::Collect(); [gc]::WaitForPendingFinalizers()
            reg unload $key 2>&1 | Out-Null
            Write-Host "  выгружен хайв: $key" -ForegroundColor DarkYellow
        }
    }
}

$IsoDir   = Join-Path $Root "iso"
$MountDir = Join-Path $IsoDir "MOUNT"
$FilesDir = Join-Path $IsoDir "FILES"

$isos = @(Get-ChildItem $IsoDir -Filter *.iso -File)
if ($isos.Count -ne 1) { throw "В папке iso должен быть ровно один .iso (сейчас: $($isos.Count))" }
$iso = $isos[0].FullName
Write-Host "ISO: $iso" -ForegroundColor Cyan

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

# --- распаковка ISO в iso\FILES ---
Write-Host "Копирую содержимое ISO..." -ForegroundColor Yellow
$disk = Mount-DiskImage -ImagePath $iso -PassThru
try {
    $letter = $null
    for ($i = 0; $i -lt 10 -and -not $letter; $i++) { Start-Sleep 1; $letter = ($disk | Get-Volume).DriveLetter }
    if (-not $letter) { throw "Не удалось получить букву диска смонтированного ISO" }
    robocopy "$($letter):\." $FilesDir /E /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy завершился с кодом $LASTEXITCODE" }
}
finally { Dismount-DiskImage -ImagePath $iso | Out-Null }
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
Write-Host "Редакция: $(($images | Where-Object ImageIndex -eq $Index).ImageName)" -ForegroundColor Cyan

# --- в образе остаётся только выбранная редакция (ESD тоже превращается в WIM) ---
$work = Join-Path $FilesDir "sources\work.wim"
Write-Host "Экспортирую редакцию в work.wim..." -ForegroundColor Yellow
Export-WindowsImage -SourceImagePath $src -SourceIndex $Index -DestinationImagePath $work -CompressionType max | Out-Null
Remove-Item $src -Force

Write-Host "Монтирую в $MountDir ..." -ForegroundColor Yellow
Mount-WindowsImage -ImagePath $work -Index 1 -Path $MountDir | Out-Null
Write-Host "Смонтировано." -ForegroundColor Green
