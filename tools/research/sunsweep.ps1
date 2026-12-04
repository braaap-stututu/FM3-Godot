param([int]$Index = 18, [string]$Name = 'sedona', [string]$Out = '', [string]$Stick = '', [int]$Steps = 16,
      [switch]$Capture, [switch]$Vc, [int]$Rb = 0)
# (2026-12-04) A boot that turns the chase camera around the car on the grid (FM3_LOOK_STICK through the debug server's
# `env`, the right stick held at each of -Steps directions) and takes a picture each way: sweep-<name>-<k>.png, to find
# a view where the game draws its sun glow (SKY_SunFlare_*). -Stick "x,y": only that direction; -Capture then freezes and
# captures a frame log there (cap-<name>.log / .png, REGPU_NO_PACKED_CONSTANTS; -Vc adds the vertex constants).
# Boots minimized, virtual pad only (FM3_MINIMIZED). Index: tour.ps1's $TourEnvs (2 Camino Viejo, 18 Sedona,
# 19 Sidewinder, 20 Silverstone, ...). -Rb N: press RB N times first (the next camera view each: bumper / bonnet views look level, so a low sun is in frame); -Stick takes several directions separated by ";".
$ErrorActionPreference = 'Continue'
$r = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\FM3-ReGPU recomp')).Path
$sp = if ($Out) { $Out } else { (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\work')).Path }
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
Push-Location $r
. "$r\tools\tour.ps1" -Run "sweep-$Name"
Pop-Location
$bootEnv = @{ REGPU_NO_PACKED_CONSTANTS = '1'; FM3_HUD = '0' }
if ($Vc) { $bootEnv['REGPU_TRACE_VC'] = '1' }
if (-not (Start-TourBoot $bootEnv)) { throw 'boot route failed' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { throw 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { throw 'pre-race menu not reached' }
Tour-Press A 14
for ($i = 0; $i -lt $Rb; $i++) { Fm3 "press RB 500" | Out-Null; Start-Sleep 2 }
$dirs = if ($Stick) { $Stick -split ";" } else {
    0..($Steps - 1) | % { $a = 2 * [math]::PI * $_ / $Steps; '{0},{1}' -f [int](32767 * [math]::Sin($a)), [int](32767 * [math]::Cos($a)) }
}
$k = 0
foreach ($d in $dirs) {
    Fm3 "env FM3_LOOK_STICK $d" | Out-Null
    Start-Sleep 3
    Fm3 "shot $sp\sweep-$Name-$k.png" | Out-Null
    "sweep $k stick $d"
    $k++
}
if ($Capture) {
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
}
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
