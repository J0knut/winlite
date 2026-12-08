param([string]$MountDir = "C:\winlite\MOUNT")

$HivePath = "HKLM\JokoWinSYSTEM"
$ServicesKey = "$HivePath\ControlSet001\Services"
$SystemHiveFile = Join-Path $MountDir "Windows\System32\config\SYSTEM"

Write-Host "Монтирую SYSTEM-хайв..." -ForegroundColor Cyan
reg load $HivePath $SystemHiveFile | Out-Null

try {
    $serviceNames = reg query $ServicesKey |
        Where-Object { $_ -match "\\Services\\([^\\]+)$" } |
        ForEach-Object { $Matches[1] }

    $results = foreach ($name in $serviceNames) {
        $lines = reg query "$ServicesKey\$name" 2>$null
        $startVal = $null
        $displayVal = $null
        foreach ($line in $lines) {
            if ($line -match "^\s*Start\s+REG_DWORD\s+0x([0-9a-fA-F]+)") {
                $startVal = [Convert]::ToInt32($Matches[1], 16)
            }
            elseif ($line -match "^\s*DisplayName\s+REG_(SZ|EXPAND_SZ)\s+(.*)$") {
                $displayVal = $Matches[2].Trim()
            }
        }
        [PSCustomObject]@{
            Name        = $name
            DisplayName = $displayVal
            Start       = $startVal
            StartText   = switch ($startVal) {
                0 { "Boot" }; 1 { "System" }; 2 { "Automatic" }; 3 { "Manual" }; 4 { "Disabled" }
                default { "?" }
            }
        }
    }

    $outFile = "$MountDir-services.csv"
    $results | Sort-Object Name | Export-Csv -Path $outFile -NoTypeInformation -Encoding UTF8
    Write-Host "Готово: $outFile" -ForegroundColor Green

    # Короткий просмотр только включённых служб прямо в консоли, без обрезки
    $results | Where-Object { $_.Start -in 0,1,2,3 } | Sort-Object Name |
        Select-Object Name, StartText | Format-Table -Wrap
}
finally {
    [gc]::Collect()
    reg unload $HivePath | Out-Null
}