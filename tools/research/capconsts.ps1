param([int]$Index = 8, [string]$Name = 'maplevalley', [string]$Out = '', [switch]$Vc, [int]$LookBackAt = 0, [int]$Rb = 0, [switch]$StageB)
# (-StageB, 2026-12-06: FM3_STAGE_B=1: what the game still draws in a stage B race frame)
# (-LookBackAt s: FM3_LOOK_BACK_AT, the right stick held down from s seconds after the first pad read: the grid camera
# looks back, e.g. at a sun behind the start; 120 lands in the pre-race menu)
# (-Vc: the vertex constants too, REGPU_TRACE_VC: "vcN = ..." lines per draw; 2026-12-03, the sun sprite's placement)
# (2026-12-01: paths relative to this script, both PCs; -Out = the folder for cap-<name>.log / .png, default the
# Godot folder's work\. Read the log's draws: "draw #n vs <hash> ps <hash>" then its "pcN = x y z w" lines)
$ErrorActionPreference = 'Continue'
$r = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\FM3-ReGPU recomp')).Path
$sp = if ($Out) { $Out } else { (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\work')).Path }
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
Push-Location $r
. "$r\tools\tour.ps1" -Run "cap-$Name"
Pop-Location
$bootEnv = @{ REGPU_NO_PACKED_CONSTANTS = '1' }
if ($Vc) { $bootEnv['REGPU_TRACE_VC'] = '1' }
if ($StageB) { $bootEnv['FM3_STAGE_B'] = '1' }
if ($LookBackAt -gt 0) { $bootEnv['FM3_LOOK_BACK_AT'] = "$LookBackAt" }
if (-not (Start-TourBoot $bootEnv)) { throw 'boot route failed' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { throw 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { throw 'pre-race menu not reached' }
Tour-Press A 11
for ($i = 0; $i -lt $Rb; $i++) { Fm3 'press RB 500' | Out-Null; Start-Sleep 2 }  # (-Rb 2: the in-car view)
Fm3 'env FM3_FREEZE_TIME 1' | Out-Null
Start-Sleep 3
Fm3 "shot $sp\cap-$Name.png" | Out-Null
$log = "$r\out\run\fm3.log"
$before = (Get-Content $log).Count
Fm3 'capture' | Out-Null
Fm3 'wait 3' | Out-Null
Start-Sleep 5
$lines = @(Get-Content $log | Select-Object -Skip $before)
$lines | Set-Content "$sp\cap-$Name.log"
"captured $($lines.Count) lines"
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
