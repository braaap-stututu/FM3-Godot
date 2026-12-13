# The loose track objects in the stream (FM3O, 2026-12-13): boots Free Play environment -Index, drives the player's car by the
# debug pad (full throttle from the start, -Steer the left stick's x), records the stream with tools\live_props.py.
#   bg_run.ps1 -Cmd 'powershell -File tools\live\props_test.ps1 -Index 19 -Out <dir> [-Seconds 40] [-Steer 0.1] [-AI]'
param([int]$Index = 19, [string]$Out, [double]$Seconds = 40, [double]$Steer = 0, [switch]$AI, [double]$FreezeOnHit = -1)
# (-FreezeOnHit s: the world stopped s seconds after the first object is hit, then recorded for 8 s: <Out>\frozen.txt)
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$env:Path = "$env:LOCALAPPDATA\Python\bin;$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
Push-Location $r; . "$r\tools\tour.ps1" -Run 'props'; Pop-Location
try {
    $e = @{ FM3_LIVE = '1'; FM3_PROP_LOG = '1' }
    if ($AI) { $e.FM3_AI_PLAYER = '1' }
    if (-not (Start-TourBoot $e)) { throw 'boot route failed' }
    for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
    if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { throw 'track select not reached' }
    Tour-Press A 2
    Start-Sleep 70
    if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { throw 'pre-race menu not reached' }
    $p = Start-Process python -ArgumentList "`"$g\frame-ir\tools\live_props.py`" --seconds $($Seconds + 14) --out `"$Out\props.json`"" -RedirectStandardOutput "$Out\props.txt" -RedirectStandardError "$Out\props.err" -PassThru -NoNewWindow
    Tour-Press A 12
    $ms = [int]($Seconds * 1000)
    if (-not $AI) {
        Fm3 "trigger r 1 $ms" | Out-Null
        if ($Steer -ne 0) { Fm3 "stick l $Steer 0 $ms" | Out-Null }
    }
    if ($FreezeOnHit -ge 0) {
        $l_ = "$r\out\run\fm3.log"; $e_ = (Get-Date).AddSeconds($Seconds)
        while ((Get-Date) -lt $e_ -and -not (Select-String $l_ -Pattern 'loose track objects moved by now' -Quiet)) { Start-Sleep -Milliseconds 50 }
        Start-Sleep -Milliseconds ([int](1000 * $FreezeOnHit))
        Fm3 'env FM3_FREEZE_TIME 1' | Out-Null
        Stop-Process -Id $p.Id -Force; Start-Sleep 2
        & python "$g\frame-ir\tools\live_props.py" --seconds 8 --out "$Out\frozen.json" > "$Out\frozen.txt"
        Fm3 "shot $Out\f.png" | Out-Null
        Copy-Item "$r\out\run\fm3.log" "$Out\fm3.log"
        return
    }
    for ($k = 0; $k -lt 5; $k++) { Start-Sleep ($Seconds / 5); Fm3 "shot $Out\s$k.png" | Out-Null }
    $p.WaitForExit(30000) | Out-Null
    Copy-Item "$r\out\run\fm3.log" "$Out\fm3.log"
}
finally {
    Get-Process fm3 -ErrorAction SilentlyContinue | ForEach-Object { $_.CloseMainWindow() | Out-Null }
    Start-Sleep 8
    Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}
