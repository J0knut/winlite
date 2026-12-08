param([string]$MountDir = "C:\winlite\MOUNT")

# Removes the Resume (CrossDeviceResume) shelluihost extensions.
# Offline image: only AppxManifest.xml exists, the StateRepository database is created at first boot.
# If the database already exists (installed system), it is fixed too (needs Python 3).

$Manifest = Join-Path $MountDir "Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\AppxManifest.xml"
$RepoDir  = Join-Path $MountDir "ProgramData\Microsoft\Windows\AppRepository"
$Srd      = Join-Path $RepoDir "StateRepository-Machine.srd"
$Backup   = Join-Path (Split-Path $MountDir -Parent) "backup-resume"

if (-not (Test-Path $Manifest)) { Write-Host "Не найден: $Manifest" -ForegroundColor Red; return }
New-Item -ItemType Directory -Path $Backup -Force | Out-Null

# --- 1. Manifest ---
takeown /f $Manifest /a | Out-Null
icacls $Manifest /grant Administrators:F | Out-Null
$bakFile = Join-Path $Backup "AppxManifest.CBS.xml"
if (-not (Test-Path $bakFile)) { Copy-Item $Manifest $bakFile }   # первый бэкап не перезаписываем

$x = New-Object xml; $x.PreserveWhitespace = $true; $x.Load($Manifest)
$ns = New-Object Xml.XmlNamespaceManager $x.NameTable
$ns.AddNamespace('uap3', 'http://schemas.microsoft.com/appx/manifest/uap/windows10/3')
$q = "//uap3:AppExtension[@Name='com.microsoft.windows.extension.shelluihost' and (@Id='CrossDeviceResumeHost' or @Id='CrossDeviceResumeService')]"
$n = @($x.SelectNodes($q, $ns))
Write-Host "Манифест: найдено $($n.Count) ($(($n | ForEach-Object { $_.Id }) -join ', '))" -ForegroundColor Cyan
if ($n.Count -gt 0) {
    foreach ($e in $n) {
        $ext = $e.ParentNode
        if ($ext.SelectNodes('uap3:AppExtension', $ns).Count -le 1) { $ext.ParentNode.RemoveChild($ext) | Out-Null }
        else { $ext.RemoveChild($e) | Out-Null }
    }
    $x.Save($Manifest)
    $y = New-Object xml; $y.Load($Manifest)
    Write-Host "Манифест: осталось $($y.SelectNodes($q, $ns).Count)" -ForegroundColor Green
} else {
    Write-Host "Манифест: уже исправлен, пропуск" -ForegroundColor DarkGray
}
icacls $Manifest /setowner "NT SERVICE\TrustedInstaller" | Out-Null

# --- 2. StateRepository (only if it already exists) ---
if (-not (Test-Path $Srd)) {
    Write-Host "База: в офлайн-образе её нет (создаётся при первой загрузке из манифеста), пропуск" -ForegroundColor DarkGray
    Write-Host "`nГотово. Бэкап: $Backup" -ForegroundColor Green
    return
}

$py = Get-Command python, py -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $py) { Write-Host "База есть, но Python не найден в PATH" -ForegroundColor Red; return }

foreach ($f in Get-ChildItem $RepoDir -Filter "StateRepository-Machine.srd*" -Force) {
    takeown /f $f.FullName /a | Out-Null
    icacls $f.FullName /grant Administrators:F | Out-Null
    Copy-Item $f.FullName $Backup -Force
}

$pyCode = @'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
for f in ('is_srjournal_enabled', 'workid', 'now'):
    c.create_function(f, 0, lambda: 0)
rows = c.execute("""select _AppExtensionID, Extension from AppExtension
  where Name='com.microsoft.windows.extension.shelluihost'
  and Id in ('CrossDeviceResumeHost','CrossDeviceResumeService')""").fetchall()
print('SRD: found', len(rows), rows)
for ax, ext in rows:
    c.execute('delete from AppExtension where _AppExtensionID=?', (ax,))
    c.execute('delete from ApplicationExtension where _ApplicationExtensionID=?', (ext,))
c.commit()
print('SRD: integrity', c.execute('pragma integrity_check').fetchone()[0])
c.execute('pragma wal_checkpoint(TRUNCATE)')
c.close()
'@
$tmp = Join-Path $env:TEMP "winlite_fix_xdr.py"
Set-Content -Path $tmp -Value $pyCode -Encoding ASCII
& $py.Source $tmp $Srd
Remove-Item $tmp -Force

Write-Host "`nГотово. Бэкапы: $Backup" -ForegroundColor Green
