param([int]$Index = 18, [string]$Track = 'Autopark', [string]$Out = '', [int]$Rb = 2, [int]$Seconds = 300,
      [double]$Tol = 6)
# (2026-12-04) A frame where FM3 draws its sun glow, from an AI-driven lap (sunlap.py turns the camera toward the sun
# and captures; LIVE.md "The sun glow"). Boots minimized, virtual pad only (tour.ps1's route), FM3_AI_PLAYER drives,
# FM3_LIVE streams the camera, REGPU_NO_PACKED_CONSTANTS + REGPU_TRACE_VC trace the constants. -Index: tour.ps1's
# $TourEnvs (18 Sedona = Autopark, the lowest sun: 16.5 deg); -Track: its folder for TrackSettings' sun; -Rb camera
# presses (2: the bumper view, level). Output: <Out>\sunlap-<k>.png / .log.
$ErrorActionPreference = 'Continue'
$r = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\FM3-ReGPU recomp')).Path
$sp = if ($Out) { $Out } else { (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\work')).Path }
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$ts = Join-Path $r "reference\rexglue recomp reference\hl360-forza3\game\disc1\Media\Tracks\$Track\TrackSettings.xml"
if (-not (Test-Path $ts)) { $ts = Join-Path (Split-Path -Parent (Split-Path -Parent $r)) "claude code projects\FM3-files\game\Media\Tracks\$Track\TrackSettings.xml" }
$m = [regex]::Match((Get-Content $ts -Raw), 'ShadowLightDirection x="([-0-9.e]+)" y="([-0-9.e]+)" z="([-0-9.e]+)"')
if (-not $m.Success) { throw "no ShadowLightDirection in $ts" }
$sun = "$($m.Groups[1].Value),$($m.Groups[2].Value),$($m.Groups[3].Value)"
"sun direction $sun"
Push-Location $r
. "$r\tools\tour.ps1" -Run "sunlap-$Track"
Pop-Location
if (-not (Start-TourBoot @{ FM3_AI_PLAYER = '1'; FM3_LIVE = '1'; REGPU_NO_PACKED_CONSTANTS = '1'; REGPU_TRACE_VC = '1'; FM3_HUD = '0' })) { throw 'boot route failed' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { throw 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { throw 'pre-race menu not reached' }
Tour-Press A 6
for ($i = 0; $i -lt $Rb; $i++) { Fm3 'press RB 500' | Out-Null; Start-Sleep 2 }
Tour-Conn
& py (Join-Path $PSScriptRoot 'sunlap.py') --sun $sun --log "$r\out\run\fm3.log" --out $sp --seconds $Seconds --tol $Tol
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
