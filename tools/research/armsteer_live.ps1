# The first-person arms against the steering in a running race (2026-11-30; the frozen grid does not animate them):
# boots Free Play environment -Index through the tour route (the Acura RSX) with REGPU_TRACE_VC=1, waits past the start
# (the player's car stays put without throttle), switches to the in-car view, then holds the left stick at each of
# -Steps and saves a capture <Out>\cap_<x>.txt each. Run through tools\bg_run.ps1.
param([int]$Index = 16, [string]$Out = "$PSScriptRoot\..\..\..\work\arms_steer_live", [int]$After = 24, [string]$Steps = '-1,0,1',
    [int]$ManuSteps = 0, [int]$CarSteps = 0)
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
if (-not $env:FM3_HUD) { $env:FM3_HUD = '0' }
Push-Location $r
. "$r\tools\tour.ps1" -Run "armsteerlive"
Pop-Location
# (-ManuSteps / -CarSteps, 2026-12-01: another car than the RSX: steps right on the Free Play manufacturer screen
# (tools\research\manuprobe.ps1: Honda = 20) and on its car list; the tour's own boot steps otherwise)
function Start-ArmsBoot {
    $env:FM3_MINIMIZED = '1'; $env:REGPU_TRACE_VC = '1'
    Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
    Remove-Item env:FM3_MINIMIZED, env:REGPU_TRACE_VC
    Start-Sleep 20
    Tour-Conn
    if (-not (Tour-Expect mainmenu { Fm3 'press A 400' | Out-Null; Start-Sleep 5 } 8 'title')) { return $false }
    Tour-Press DOWN 1; Tour-Press A 4
    Tour-Press A 5                                      # Quick Race: the manufacturer screen
    for ($i = 0; $i -lt $ManuSteps; $i++) { Tour-Press RIGHT 1.0 }
    Tour-Press A 5                                      # its car list
    for ($i = 0; $i -lt $CarSteps; $i++) { Fm3 'hold RIGHT' | Out-Null; Start-Sleep -Milliseconds 120; Fm3 'release RIGHT' | Out-Null; Start-Sleep 2 }
    Fm3 "shot $Out\car_pick.png" | Out-Null
    if (-not (Tour-Expect assists { Tour-Press A 5 } 3 'assists')) { return $false }
    if (-not (Tour-Expect envselect { Tour-Press A 4 } 1 'envselect')) { return $false }
    $true
}
$booted = if ($ManuSteps -gt 0 -or $CarSteps -gt 0) { Start-ArmsBoot } else { Start-TourBoot @{ REGPU_TRACE_VC = '1' } }
if (-not $booted) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'boot route failed' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'pre-race menu not reached' }
Tour-Press A $After  # (past the countdown: the race runs, the player's car waits without throttle)
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
$log = "$r\out\run\fm3.log"
foreach ($x in ($Steps -split ',')) {
    Fm3 "stick l $x 0 -1" | Out-Null
    Start-Sleep 2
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
