# Общие функции для mount.ps1 и unmount.ps1.
# Это не шаг сборки: build.ps1 запускает только то, что перечислено в $Steps.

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

function Find-Oscdimg {
    @(
        (Get-Command oscdimg.exe -ErrorAction SilentlyContinue).Source,
        "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"
    ) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
}
