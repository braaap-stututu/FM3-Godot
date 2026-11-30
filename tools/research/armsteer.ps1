# The first-person arms' pose against the steering (2026-11-30): one hidden boot to the frozen grid, in-car, with
# REGPU_TRACE_VC=1; for each stick value the left stick is held there and one capture taken (the arm draws' bone
# palettes: vc60.., 3 rows a bone, armsdump.ps1 / fm3_driver_fp.py). Output <Out>\cap_<x>.txt. Run through bg_run.
param([string]$Out = "$PSScriptRoot\..\..\..\work\arms_steer", [string]$Steps = '-1,-0.5,0,0.5,1')
$ErrorActionPreference = 'Continue'
$godot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$r = Join-Path (Split-Path -Parent $godot) 'FM3-ReGPU recomp'
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$log = "$r\out\run\fm3.log"; $t0 = Get-Date
$env:FM3_GRID_TEST = '1'; $env:FM3_MINIMIZED = '1'; $env:FM3_HUD = '0'; $env:REGPU_TRACE_VC = '1'
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
while (((Get-Date) - $t0).TotalSeconds -lt 180) { Start-Sleep 3; if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $t0 -and ((Get-Content $log -Raw) -match 'grid test: frozen')) { break } }
foreach ($v in 'FM3_GRID_TEST', 'FM3_MINIMIZED', 'FM3_HUD', 'REGPU_TRACE_VC') { Set-Item "Env:$v" '' }
. "$r\tools\fm3ctl.ps1"
Start-Sleep 5
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
foreach ($x in ($Steps -split ',')) {
    Fm3 "stick l $x 0 -1" | Out-Null
    Start-Sleep 3
    Fm3 "shot $Out\view_$x.png" | Out-Null
    $before = (Get-Content $log).Count
    Fm3 'capture' | Out-Null
    Fm3 'wait 3' | Out-Null
    Start-Sleep 4
    @(Get-Content $log | Select-Object -Skip $before) | Set-Content "$Out\cap_$x.txt"
}
Fm3 'stick l 0 0 -1' | Out-Null
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
