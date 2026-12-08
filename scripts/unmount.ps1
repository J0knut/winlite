param(
    [string]$Root = (Split-Path $PSScriptRoot -Parent),
    [switch]$Discard      # выкинуть изменения и не собирать ISO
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
$OutDir   = Join-Path $Root "output"
$Unattend = Join-Path $Root "autounattend.xml"
$work     = Join-Path $FilesDir "sources\work.wim"
$final    = Join-Path $FilesDir "sources\install.wim"

Unload-MountHives $MountDir

if ($Discard) {
    Dismount-WindowsImage -Path $MountDir -Discard | Out-Null
    Write-Host "Изменения отменены, образ демонтирован." -ForegroundColor Magenta
    return
}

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
if (Test-Path $Unattend) {
    Copy-Item $Unattend (Join-Path $FilesDir "autounattend.xml") -Force
    Write-Host "autounattend.xml добавлен." -ForegroundColor Green
}

# --- сборка ISO ---
$oscdimg = @(
    (Get-Command oscdimg.exe -ErrorAction SilentlyContinue).Source,
    "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $oscdimg) { throw "oscdimg.exe не найден (нужен ADK, компонент Deployment Tools). Файлы образа лежат в $FilesDir" }
$oscDir = Split-Path $oscdimg

$etfs = Join-Path $FilesDir "boot\etfsboot.com"
$efi  = Join-Path $FilesDir "efi\microsoft\boot\efisys.bin"
if (-not (Test-Path $etfs)) { $etfs = Join-Path $oscDir "etfsboot.com" }
if (-not (Test-Path $efi))  { $efi  = Join-Path $oscDir "efisys.bin" }

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$isoName = (Get-ChildItem $IsoDir -Filter *.iso -File | Select-Object -First 1).BaseName
$outIso  = Join-Path $OutDir "$isoName-winlite.iso"
if (Test-Path $outIso) { Remove-Item $outIso -Force }

Write-Host "Собираю ISO..." -ForegroundColor Yellow
$oscArgs = "-m -o -u2 -udfver102 -bootdata:2#p0,e,b`"$etfs`"#pEF,e,b`"$efi`" -lWINLITE `"$FilesDir`" `"$outIso`""
$p = Start-Process -FilePath $oscdimg -ArgumentList $oscArgs -NoNewWindow -Wait -PassThru
if ($p.ExitCode -ne 0) { throw "oscdimg завершился с кодом $($p.ExitCode). Файлы образа лежат в $FilesDir" }

Remove-Item $FilesDir -Recurse -Force
Write-Host "Готово: $outIso" -ForegroundColor Green
