# The game's track lightmap (fetch 10) in a running Free Play race (2026-12-01): to set our shade map against it. Boots
# environment -Index through the tour route (REGPU_TRACE_VC=1; -ManuSteps / -CarSteps pick the car as
# armsteer_live.ps1), waits past the countdown, switches to the in-car view and captures: <Out>\cap.txt (each draw
# with its constants: a cockpit draw's t10 address, vc8-11 the car's world matrix, vc11-13 the projection) and the
# resolved targets in the recomp's out\run\out\res (<address>_WxH_vN.png). Run through tools\bg_run.ps1.
param([int]$Index = 16, [string]$Out = "$PSScriptRoot\..\..\..\work\tlm_live", [int]$After = 24, [int]$ManuSteps = 20, [int]$CarSteps = 4)
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
if (-not $env:FM3_HUD) { $env:FM3_HUD = '0' }
Push-Location $r
. "$r\tools\tour.ps1" -Run "tlmlive"
Pop-Location
$env:FM3_MINIMIZED = '1'; $env:REGPU_TRACE_VC = '1'
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
Remove-Item env:FM3_MINIMIZED, env:REGPU_TRACE_VC
Start-Sleep 20
Tour-Conn
if (-not (Tour-Expect mainmenu { Fm3 'press A 400' | Out-Null; Start-Sleep 5 } 8 'title')) { throw 'no main menu' }
Tour-Press DOWN 1; Tour-Press A 4
Tour-Press A 5
for ($i = 0; $i -lt $ManuSteps; $i++) { Tour-Press RIGHT 1.0 }
Tour-Press A 5
for ($i = 0; $i -lt $CarSteps; $i++) { Fm3 'hold RIGHT' | Out-Null; Start-Sleep -Milliseconds 120; Fm3 'release RIGHT' | Out-Null; Start-Sleep 2 }
if (-not (Tour-Expect assists { Tour-Press A 5 } 3 'assists')) { throw 'assists' }
if (-not (Tour-Expect envselect { Tour-Press A 4 } 1 'envselect')) { throw 'envselect' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { throw 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { throw 'pre-race menu not reached' }
Tour-Press A $After
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
Fm3 "shot $Out\view.png" | Out-Null
$log = "$r\out\run\fm3.log"
$before = (Get-Content $log).Count
Fm3 'capture' | Out-Null
Fm3 'wait 3' | Out-Null
Start-Sleep 6
@(Get-Content $log | Select-Object -Skip $before) | Set-Content "$Out\cap.txt"
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
