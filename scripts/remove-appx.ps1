param(
    [Parameter(Mandatory=$true)][string]$MountDir,
    [string]$PackagesConfig = "$PSScriptRoot\..\config\appx-remove.json"
)

$PackagesToRemove = Get-Content $PackagesConfig -Raw | ConvertFrom-Json

Write-Host "Текущие Provisioned Appx пакеты в образе:" -ForegroundColor Cyan
$installed = Get-AppxProvisionedPackage -Path $MountDir
$installed | Select-Object DisplayName, PackageName | Sort-Object DisplayName | Format-Table -AutoSize

Write-Host "`nНачинаю удаление..." -ForegroundColor Yellow
foreach ($pattern in $PackagesToRemove) {
    $matches = $installed | Where-Object { $_.PackageName -like "$pattern*" -or $_.DisplayName -like "$pattern*" }
    if (-not $matches) {
        Write-Host "  [пропуск] не найдено по шаблону: $pattern" -ForegroundColor DarkGray
        continue
    }
    foreach ($pkg in $matches) {
        Write-Host "  Удаляю: $($pkg.DisplayName) ($($pkg.PackageName))" -ForegroundColor Green
        try {
            Remove-AppxProvisionedPackage -Path $MountDir -PackageName $pkg.PackageName -ErrorAction Stop | Out-Null
        } catch {
            Write-Host "    ОШИБКА: $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

Write-Host "`nГотово. Остались в образе:" -ForegroundColor Cyan
Get-AppxProvisionedPackage -Path $MountDir | Select-Object DisplayName, PackageName | Sort-Object DisplayName | Format-Table -AutoSize