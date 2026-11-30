# The game's mirror camera on another car (2026-11-30): boots Free Play environment -Index through the tour route (the
# Acura RSX) with REGPU_TRACE_VC=1, freezes in the countdown, switches to the in-car view (RB twice: the first press is
# dropped) and saves one capture's log to <Out>\cap.txt; then tools\research\mirrorcam.py <Out>\cap.txt decodes the rear
# camera (the 384 x 128 pass) against the main view. Run through tools\bg_run.ps1.
param([int]$Index = 16, [string]$Out = "$PSScriptRoot\..\..\..\work\mirrorcam", [int]$FreezeAfter = 16)
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
if (-not $env:FM3_HUD) { $env:FM3_HUD = '0' }
Push-Location $r
. "$r\tools\tour.ps1" -Run "mirrorcam"
Pop-Location
if (-not (Start-TourBoot @{ REGPU_TRACE_VC = '1' })) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'boot route failed' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'pre-race menu not reached' }
Tour-Press A $FreezeAfter  # (8 s still showed the pre-race intro camera, where RB does not switch views)
Fm3 'env FM3_FREEZE_TIME 1' | Out-Null
Start-Sleep 2
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
Fm3 "shot $Out\view.png" | Out-Null
$log = "$r\out\run\fm3.log"
$before = (Get-Content $log).Count
Fm3 'capture' | Out-Null
Fm3 'wait 3' | Out-Null
Start-Sleep 5
@(Get-Content $log | Select-Object -Skip $before) | Set-Content "$Out\cap.txt"
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
