param(
    [string]$MountDir = "C:\winlite\MOUNT",
    [string]$ServicesConfig = "$PSScriptRoot\..\config\services-disable.json"
)

$ServicesToDisable = Get-Content $ServicesConfig -Raw | ConvertFrom-Json
# Эти службы ещё и запираются: SYSTEM и TrustedInstaller не смогут вернуть Start
$LockServices = @("wuauserv", "UsoSvc", "WaaSMedicSvc", "DoSvc", "BITS")

$SysName  = "WINLITE_SYS"
$SoftName = "WINLITE_SOFT"
reg load "HKLM\$SysName"  (Join-Path $MountDir "Windows\System32\config\SYSTEM")   | Out-Null
reg load "HKLM\$SoftName" (Join-Path $MountDir "Windows\System32\config\SOFTWARE") | Out-Null

try {
    # Привилегии на захват владения (без них TakeOwnership не работает)
    if (-not ('WinlitePriv' -as [type])) {
        Add-Type @'
using System; using System.Runtime.InteropServices;
public static class WinlitePriv {
    [StructLayout(LayoutKind.Sequential, Pack = 1)] struct TP { public int Count; public long Luid; public int Attr; }
    [DllImport("advapi32.dll")] static extern bool OpenProcessToken(IntPtr h, int acc, out IntPtr tok);
    [DllImport("advapi32.dll")] static extern bool LookupPrivilegeValue(string s, string n, out long luid);
    [DllImport("advapi32.dll")] static extern bool AdjustTokenPrivileges(IntPtr tok, bool dis, ref TP n, int len, IntPtr p, IntPtr r);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    public static void Enable(string name) {
        IntPtr tok; OpenProcessToken(GetCurrentProcess(), 0x28, out tok);
        TP tp = new TP(); tp.Count = 1; tp.Attr = 2;
        LookupPrivilegeValue(null, name, out tp.Luid);
        AdjustTokenPrivileges(tok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
    }
}
'@
    }
    [WinlitePriv]::Enable("SeTakeOwnershipPrivilege")
    [WinlitePriv]::Enable("SeRestorePrivilege")

    $R      = [Microsoft.Win32.Registry]::LocalMachine
    $RW     = [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree
    $Admins = New-Object Security.Principal.SecurityIdentifier "S-1-5-32-544"
    $System = New-Object Security.Principal.SecurityIdentifier "S-1-5-18"
    $Users  = New-Object Security.Principal.SecurityIdentifier "S-1-5-32-545"

    $all = @($ServicesToDisable) + $LockServices | Select-Object -Unique
    foreach ($name in $all) {
        $path = "$SysName\ControlSet001\Services\$name"
        $lock = $LockServices -contains $name
        try {
            $k = $R.OpenSubKey($path)
            if (-not $k) { Write-Host "  [пропуск] нет службы: $name" -ForegroundColor DarkGray; continue }
            $k.Close()

            if ($lock) {
                # владелец -> Администраторы
                $k = $R.OpenSubKey($path, $RW, [Security.AccessControl.RegistryRights]::TakeOwnership)
                $s = New-Object Security.AccessControl.RegistrySecurity
                $s.SetOwner($Admins); $k.SetAccessControl($s); $k.Close()
                # ACL: Администраторы полный доступ, SYSTEM и Users только чтение, без наследования
                $k = $R.OpenSubKey($path, $RW, [Security.AccessControl.RegistryRights]::ChangePermissions)
                $s = New-Object Security.AccessControl.RegistrySecurity
                $s.SetAccessRuleProtection($true, $false)
                $s.AddAccessRule((New-Object Security.AccessControl.RegistryAccessRule $Admins, 'FullControl', 'Allow'))
                $s.AddAccessRule((New-Object Security.AccessControl.RegistryAccessRule $System, 'ReadKey', 'Allow'))
                $s.AddAccessRule((New-Object Security.AccessControl.RegistryAccessRule $Users,  'ReadKey', 'Allow'))
                $k.SetAccessControl($s); $k.Close()
            }

            $k = $R.OpenSubKey($path, $true)
            $k.SetValue("Start", 4, [Microsoft.Win32.RegistryValueKind]::DWord)
            $k.Close()

            $k = $R.OpenSubKey($path)
            $tag = if ($lock) { " (заперто)" } else { "" }
            Write-Host "  $name Start=$($k.GetValue('Start'))$tag" -ForegroundColor Green
            $k.Close()
        }
        catch {
            Write-Host "  ОШИБКА $name : $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    # Политики Windows Update
    $wu = "HKLM\$SoftName\Policies\Microsoft\Windows\WindowsUpdate"
    reg add "$wu\AU" /v NoAutoUpdate /t REG_DWORD /d 1 /f | Out-Null
    reg add "$wu\AU" /v AUOptions /t REG_DWORD /d 1 /f | Out-Null
    reg add $wu /v DisableWindowsUpdateAccess /t REG_DWORD /d 1 /f | Out-Null
    reg add $wu /v SetDisableUXWUAccess /t REG_DWORD /d 1 /f | Out-Null
    reg add $wu /v DoNotConnectToWindowsUpdateInternetLocations /t REG_DWORD /d 1 /f | Out-Null
    Write-Host "  Политики WU применены" -ForegroundColor Green
}
finally {
    [gc]::Collect()
    [gc]::WaitForPendingFinalizers()
    [gc]::Collect()
    reg unload "HKLM\$SysName"  | Out-Null
    reg unload "HKLM\$SoftName" | Out-Null
}

Write-Host "`nГотово." -ForegroundColor Green