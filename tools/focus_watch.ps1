# focus_watch.ps1: log every change of the foreground window (process, class, title) for -Seconds, to check that test
# runs (FM3, Godot, consoles) never take focus from the user.
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\focus_watch.ps1 -Seconds 180 -Out <log>
param([int]$Seconds = 120, [string]$Out = "$env:TEMP\focus_watch.log")
Add-Type -Namespace FW -Name U -MemberDefinition @'
[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(System.IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(System.IntPtr h, System.Text.StringBuilder s, int n);
'@
function Describe($h) {
    $procId = [uint32]0; [void][FW.U]::GetWindowThreadProcessId($h, [ref]$procId)
    $c = New-Object Text.StringBuilder 128; [void][FW.U]::GetClassName($h, $c, 128)
    $t = New-Object Text.StringBuilder 128; [void][FW.U]::GetWindowText($h, $t, 128)
    $n = try { (Get-Process -Id $procId -ErrorAction Stop).ProcessName } catch { '?' }
    "$n ($procId) class=$c title=`"$t`""
}
$last = [IntPtr]::Zero
$end = (Get-Date).AddSeconds($Seconds)
"[$(Get-Date -f HH:mm:ss.fff)] watching $Seconds s" | Set-Content $Out
# also every new console window host: a program that opens a console of its own gets a Windows Terminal window on the
# user's desktop (default terminal delegation), even when started from another desktop
$hosts = 'WindowsTerminal', 'OpenConsole'
$seen = @{}; Get-Process $hosts -ErrorAction SilentlyContinue | ForEach-Object { $seen[$_.Id] = $true }
$tick = 0
while ((Get-Date) -lt $end) {
    $h = [FW.U]::GetForegroundWindow()
    if ($h -ne $last) { "[$(Get-Date -f HH:mm:ss.fff)] $(Describe $h)" | Add-Content $Out; $last = $h }
    if ((++$tick % 10) -eq 0) {
        Get-Process $hosts -ErrorAction SilentlyContinue | Where-Object { -not $seen[$_.Id] } | ForEach-Object {
            $seen[$_.Id] = $true; "[$(Get-Date -f HH:mm:ss.fff)] NEW CONSOLE HOST $($_.ProcessName) ($($_.Id))" | Add-Content $Out }
    }
    Start-Sleep -Milliseconds 25
}
"[$(Get-Date -f HH:mm:ss.fff)] done" | Add-Content $Out
