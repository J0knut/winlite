param([string]$MountDir = "C:\winlite\MOUNT")

# Удаляет из манифеста Store поставщик поиска:
#  - appExtension com.microsoft.windowsSearch (Id MicrosoftStore-WSB)
#  - appService  microsoft-store-windowssearch (WinStore.Tasks.WindowsSearchTask)

$pkg = Get-AppxProvisionedPackage -Path $MountDir | Where-Object DisplayName -eq 'Microsoft.WindowsStore' | Select-Object -First 1
if (-not $pkg) { Write-Host "Store в образе нет, пропуск" -ForegroundColor DarkGray; return }

$loc = $pkg.InstallLocation -replace '^%SYSTEMDRIVE%', $MountDir.TrimEnd('\')
Write-Host "Пакет: $($pkg.PackageName)" -ForegroundColor DarkGray

if ($loc -like '*AppxBundleManifest.xml') {
    # Набор: расширения лежат в манифесте основного пакета в соседней папке
    [xml]$b = Get-Content $loc -Raw -Encoding UTF8
    $name = $b.Bundle.Identity.Name
    $pub  = ($pkg.PackageName -split '_')[-1]
    $apps = @($b.Bundle.Packages.Package | Where-Object Type -eq 'application')
    $main = $apps | Where-Object Architecture -eq 'x64' | Select-Object -First 1
    if (-not $main) { $main = $apps | Select-Object -First 1 }
    $folder   = "{0}_{1}_{2}__{3}" -f $name, $main.Version, $main.Architecture, $pub
    $Manifest = Join-Path $MountDir "Program Files\WindowsApps\$folder\AppxManifest.xml"
} else {
    $Manifest = $loc
    $folder   = Split-Path (Split-Path $loc -Parent) -Leaf
}
Write-Host "Манифест: $Manifest" -ForegroundColor DarkGray
if (-not (Test-Path $Manifest)) { throw "Не найден манифест основного пакета: $Manifest" }

$Backup = Join-Path (Split-Path $MountDir -Parent) "backup-store-search"
New-Item -ItemType Directory -Path $Backup -Force | Out-Null

takeown /f $Manifest /a | Out-Null
icacls $Manifest /grant Administrators:F | Out-Null
$bakFile = Join-Path $Backup "$folder.AppxManifest.xml"
if (-not (Test-Path $bakFile)) { Copy-Item $Manifest $bakFile }

$x = New-Object xml; $x.PreserveWhitespace = $true; $x.Load($Manifest)
$q = "//*[local-name()='Extension'][" +
     ".//*[local-name()='AppExtension' and @Name='com.microsoft.windowsSearch' and @Id='MicrosoftStore-WSB']" +
     " or .//*[local-name()='AppService' and @Name='microsoft-store-windowssearch']]"
$n = @($x.SelectNodes($q))
Write-Host "Найдено блоков: $($n.Count) (ожидается 2)" -ForegroundColor Cyan

if ($n.Count -gt 0) {
    foreach ($e in $n) { $e.ParentNode.RemoveChild($e) | Out-Null }
    $x.Save($Manifest)
    $y = New-Object xml; $y.Load($Manifest)
    Write-Host "Осталось: $($y.SelectNodes($q).Count)" -ForegroundColor Green
} elseif ((Get-Content $bakFile -Raw) -match 'microsoft-store-windowssearch') {
    Write-Host "Уже исправлен (в бэкапе блоки есть, в манифесте нет)" -ForegroundColor DarkGray
} else {
    Write-Host "В манифесте нет поставщика поиска. Это не тот файл или другая версия Store" -ForegroundColor Yellow
}
icacls $Manifest /setowner "NT SERVICE\TrustedInstaller" | Out-Null