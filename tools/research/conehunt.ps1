# Where the game keeps its physics props (cones, markers; 2026-12-13): boots a Free Play track with the AI driving the
# player's car, freezes the countdown, searches the guest memory for each prop's x of CollObjs.xml (debug server
# findhex), dumps the memory round every hit, lets the race run -RaceSeconds seconds, freezes and dumps the same places again.
# The places that changed are the moving props. Output: <Out>\a_<k>_<addr>.hex, b_<k>_<addr>.hex, hits.txt, pictures.
#   bg_run.ps1 -Cmd 'powershell -File tools\research\conehunt.ps1 -Index 17 -Xml <CollObjs.xml> -Out <dir>' -Env 'FM3_AI_PLAYER=1'
param([int]$Index = 17, [string]$Xml, [string]$Out, [double]$RaceSeconds = 60, [int]$Max = 200, [int]$Before = 1024, [int]$After = 2048)
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:LOCALAPPDATA\Python\bin;$env:Path"
$env:FM3_AI_PLAYER = '1'
Push-Location $r; . "$r\tools\tour.ps1" -Run 'conehunt'; Pop-Location
try {
    if (-not (Start-TourBoot @{ FM3_LIVE = '1' })) { throw 'boot route failed' }
    for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
    if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { throw 'track select not reached' }
    Tour-Press A 2
    Start-Sleep 70
    if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { throw 'pre-race menu not reached' }
    Tour-Press A 8
    Fm3 'env FM3_FREEZE_TIME 1' | Out-Null
    Start-Sleep 2
    Fm3 "shot $Out\a.png" | Out-Null
    $c = [Globalization.CultureInfo]::InvariantCulture
    $xs = [regex]::Matches((Get-Content $Xml -Raw), '<Pos x="([-0-9.eE+]+)"') | Select-Object -First $Max | ForEach-Object { $_.Groups[1].Value }
    $places = @(); $k = 0
    foreach ($x in $xs) {
        $b = [BitConverter]::GetBytes([single]::Parse($x, $c)); [Array]::Reverse($b)
        $hex = -join ($b | ForEach-Object { $_.ToString('X2') })
        $res = Fm3 "findhex $hex"
        "$k $x $hex $res" | Add-Content "$Out\hits.txt"
        foreach ($m in [regex]::Matches($res, '"([0-9A-F]{8})"')) { $places += , @($k, $m.Groups[1].Value) }
        $k++
    }
    function Save-Places($tag) {
        foreach ($p in $places) {
            $a = [Convert]::ToUInt32($p[1], 16) - $Before
            $h = Fm3 ('peek {0:X8} {1}' -f $a, ($Before + $After))
            ($h -replace '.*"hex":"([0-9A-F]*)".*', '$1') | Set-Content "$Out\$($tag)_$($p[0])_$($p[1]).hex"
        }
    }
    Save-Places a
    Fm3 'env FM3_FREEZE_TIME 0' | Out-Null
    Start-Sleep $RaceSeconds
    Fm3 'env FM3_FREEZE_TIME 1' | Out-Null
    Start-Sleep 2
    Fm3 "shot $Out\b.png" | Out-Null
    Save-Places b
    "places $($places.Count)"
}
finally {
    Get-Process fm3 -ErrorAction SilentlyContinue | ForEach-Object { $_.CloseMainWindow() | Out-Null }
    Start-Sleep 8
    Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}
