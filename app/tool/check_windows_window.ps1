param([Parameter(Mandatory)][string]$Executable)

$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class YotaWindowCheck
{
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect
    {
        public int Left, Top, Right, Bottom;
    }

    [DllImport("user32.dll")]
    public static extern bool GetClientRect(IntPtr window, out Rect rect);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
    public static extern int GetWindowLong(IntPtr window, int index);

    [DllImport("user32.dll")]
    public static extern uint GetDpiForWindow(IntPtr window);
}
'@

$path = (Resolve-Path -LiteralPath $Executable).Path
$process = Start-Process -FilePath $path -WorkingDirectory (Split-Path -Parent $path) -PassThru
try {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $window = [IntPtr]::Zero
    while ($timer.Elapsed.TotalSeconds -lt 35) {
        $process.Refresh()
        if ($process.HasExited) {
            throw "YotaVPN exited with code $($process.ExitCode) before showing a window."
        }
        $window = $process.MainWindowHandle
        if ($window -ne [IntPtr]::Zero) {
            break
        }
        Start-Sleep -Milliseconds 200
    }
    if ($window -eq [IntPtr]::Zero) {
        throw 'YotaVPN did not show a window.'
    }

    $client = [YotaWindowCheck+Rect]::new()
    if (-not [YotaWindowCheck]::GetClientRect($window, [ref]$client)) {
        throw 'Could not measure the YotaVPN client area.'
    }
    $dpi = [YotaWindowCheck]::GetDpiForWindow($window)
    $width = $client.Right - $client.Left
    $height = $client.Bottom - $client.Top
    if ($width -ne [Math]::Floor(420 * $dpi / 96) -or $height -ne [Math]::Floor(620 * $dpi / 96)) {
        throw "Unexpected client area ${$width}x${$height} at $dpi DPI."
    }

    $style = [YotaWindowCheck]::GetWindowLong($window, -16)
    $resizeOrMaximize = 0x00040000 -bor 0x00010000
    if ($style -eq 0 -or ($style -band $resizeOrMaximize) -ne 0) {
        throw "Unexpected window style $style."
    }
    Write-Host "Fixed 420x620 logical client area verified at $dpi DPI."
} finally {
    if (-not $process.HasExited) {
        [void]$process.CloseMainWindow()
        if (-not $process.WaitForExit(5000)) {
            $process.Kill()
        }
    }
    $process.Dispose()
}
