# The race's start time (2026-12-05, stage B with Godot's HUD): on the full route (pre-race menu, then the race) the
# streamed race clock (physics object +2772, FM3E v9) runs on from the race's load, while the game's HUD counts from
# the start. Boots through the tour route into a Free Play race (-Index), lets it run, then twice (-T1 / -T2 s after
# the pre-race menu's "start") freezes, shoots the game's frame (its HUD's race time) and dumps 4 KB of the player's
# physics object and race participant (the addresses from the game log). Offline: a float that stays constant and
# equals clock - HUD time is the start (racestart.py).
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\research\racestart.ps1 -Out <dir> [-Index 16]
param([string]$Out, [int]$Index = 16, [double]$T1 = 14, [double]$T2 = 24)
$ErrorActionPreference = 'Continue'
$r = (Resolve-Path "$PSScriptRoot\..\..\..\..\FM3-ReGPU recomp").Path
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
Push-Location $r
. "$r\tools\tour.ps1" -Run "racestart"
Pop-Location
if (-not (Start-TourBoot @{ FM3_LIVE = '1' })) { throw 'boot route failed' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { throw 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { throw 'pre-race menu not reached' }
$log = "$r\out\run\fm3.log"
Tour-Press A 1
$sw = [Diagnostics.Stopwatch]::StartNew()
$k = 0
foreach ($t in @($T1, $T2)) {
    while ($sw.Elapsed.TotalSeconds -lt $t) { Start-Sleep -Milliseconds 100 }
    Fm3 'env FM3_FREEZE_TIME 1' | Out-Null
    Start-Sleep 1.5
    Fm3 "shot $Out\hud$k.png" | Out-Null
    $m = Select-String -Path $log -Pattern 'player race participant ([0-9A-F]{8}) \(physics ([0-9A-F]{8})\)' | Select-Object -Last 1
    if (-not $m) { "no participant / physics address in the log"; break }
    $part = [Convert]::ToUInt32($m.Matches[0].Groups[1].Value, 16); $phys = [Convert]::ToUInt32($m.Matches[0].Groups[2].Value, 16)
    foreach ($o in @(@('phys', $phys), @('part', $part))) {
        $hex = ''
        foreach ($off in 0, 1024, 2048, 3072) {
            $res = (Fm3 ("peek {0:X8} 1024" -f ($o[1] + $off))) | Out-String
            $hex += if ($res -match '"hex":"([0-9A-F]*)"') { $Matches[1] } else { '00' * 1024 }
        }
        $bytes = [byte[]]::new($hex.Length / 2)
        for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($hex.Substring(2 * $i, 2), 16) }
        [IO.File]::WriteAllBytes("$Out\$($o[0])$k.bin", $bytes)
    }
    "sample $k at $([int]$sw.Elapsed.TotalSeconds) s: physics $('{0:X8}' -f $phys), participant $('{0:X8}' -f $part)"
    $k++
    $sw.Stop(); Start-Sleep 1
    Fm3 'env FM3_FREEZE_TIME 0' | Out-Null
    $sw.Start()
}
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
