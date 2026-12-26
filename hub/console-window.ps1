# Shows or hides the console window of a process (used for VisionClaude's Claude Code window).
param([Parameter(Mandatory = $true)][int]$ProcessId, [ValidateSet('hide', 'show')][string]$Action = 'hide')
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class ConsoleWin {
  [DllImport("kernel32.dll")] public static extern bool FreeConsole();
  [DllImport("kernel32.dll")] public static extern bool AttachConsole(uint pid);
  [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
}
"@
[void][ConsoleWin]::FreeConsole()
if (-not [ConsoleWin]::AttachConsole([uint32]$ProcessId)) { 'no-console'; exit 1 }
$h = [ConsoleWin]::GetConsoleWindow()
[void][ConsoleWin]::FreeConsole()
if ($h -eq [IntPtr]::Zero) { 'no-window'; exit 1 }
if ($Action -eq 'hide') { [void][ConsoleWin]::ShowWindow($h, 0) } else { [void][ConsoleWin]::ShowWindow($h, 9); [void][ConsoleWin]::SetForegroundWindow($h) }
'ok'
