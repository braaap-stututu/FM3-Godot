# bg_run.ps1: run a command line (Godot, Python, a build, the live tests, FM3) so it cannot disturb the user: on a
# separate, invisible Windows desktop ("fm3bg"), so no window it or its children open (consoles, FM3, Godot) can take
# the focus or show up, at below-normal or idle priority (inherited by everything it starts).
#
#   & frame-ir\tools\bg_run.ps1 -Cmd '<cmd.exe command line>' [-Priority low|belownormal] [-Log <file>]
#
# Checked 2026-11-29 with tools\focus_watch.ps1: a whole live_compare run (FM3 + Godot) changed the foreground window
# zero times, same numbers as on the user's desktop. Started on the user's own desktop instead, FM3's console (Windows
# Terminal), FM3's window and Godot's window each took the focus, Godot's even with display/window/size/no_focus.
# Windows on that desktop are not found by CloseMainWindow from this desktop: close them from a command run here too.
# Parallelism is up to the command (ninja -j, Python thread pools); OMP / OpenBLAS / MKL threads are capped at 4.
param(
    [Parameter(Mandatory = $true)][string]$Cmd,
    [ValidateSet('low', 'belownormal')][string]$Priority = 'low',
    [string]$Log = '',
    [string]$Env = ''
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\quiet_start.ps1"
foreach ($v in 'OMP_NUM_THREADS', 'OPENBLAS_NUM_THREADS', 'MKL_NUM_THREADS') { Set-Item "env:$v" '4' }
# the command goes through a temporary .cmd file, so its quoting reaches cmd.exe unchanged
$bat = Join-Path $env:TEMP ("bg_run_{0}.cmd" -f [guid]::NewGuid().ToString('N'))
try {
    $line = if ($Log) { "$Cmd > `"$Log`" 2>&1" } else { $Cmd }
    $sets = ''
    foreach ($e in ($Env -split ';')) { if ($e.Trim()) { $sets += "set `"$($e.Trim())`"`r`n" } }
    "@echo off`r`n$sets$line`r`nexit /b %errorlevel%`r`n" | Set-Content -Encoding ascii -NoNewline $bat
    $p = Start-Quiet -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList "/c `"$bat`"" -Desktop 'fm3bg' `
        -Idle:($Priority -eq 'low')
    $p.WaitForExit()
    $code = $p.ExitCode
} finally {
    if (Test-Path $bat) { Remove-Item $bat -Force }
}
exit $code
