# In-car steering check (2026-11-30): the game's arms and wheel against the viewer's at several held stick values.
# Boots FM3 (FM3_LIVE) through the tour route into a Free Play race (as live_track.ps1), waits past the countdown (the
# race runs, the player's car stands without throttle: the arms animate only in a running race), switches to the in-car
# view, starts world_view.gd --live beside it and for each step holds the left stick at x, then saves both pictures and
# compares them (compare.gd; -Crop to measure the wheel and hands only).
#
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\live\live_steer.ps1 -Index 18 -Gltf <abs>\out\world\roadatlanta.gltf
#       [-Steps "-1,-0.5,0,0.5,1"] [-After 24] [-Crop "0.3,0.68,0.42,0.32"] (fractions of the picture)
#
# Output: frame-ir\out\live\steer\<Name>_<x>-{game,godot,cmp}.png and a compare line per step. Run through bg_run.ps1.
param([Parameter(Mandatory = $true)][int]$Index, [Parameter(Mandatory = $true)][string]$Gltf, [string]$Name = '',
    [string]$Steps = '-1,-0.5,0,0.5,1', [double]$After = 24, [string]$ViewerArgs = '', [string]$Crop = '',
    [string]$Variants = '', [int]$ManuSteps = 0, [int]$CarSteps = 0, [int]$Views = 2)
$ErrorActionPreference = 'Continue'
if (-not $env:FM3_UPSCALER) { $env:FM3_UPSCALER = 'off' }
if (-not $env:FM3_MSAA) { $env:FM3_MSAA = '4' }
if (-not $env:FM3_HUD) { $env:FM3_HUD = '0' }
if (-not $env:FM3_EXPO_INSTANT) { $env:FM3_EXPO_INSTANT = '1' }
if (-not $env:FM3_AA) { $env:FM3_AA = 'off' }
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
if (-not $Name) { $Name = [IO.Path]::GetFileNameWithoutExtension($Gltf) }
$out = "$g\frame-ir\out\live\steer"
New-Item -ItemType Directory -Force $out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
Push-Location $r
. "$r\tools\tour.ps1" -Run "steer-$Name"
Pop-Location
# (-ManuSteps / -CarSteps, 2026-12-01: another car than the RSX, as tools\research\armsteer_live.ps1: Honda = 20, its
# CR-X SiR = 4)
function Start-CarBoot {
    $env:FM3_MINIMIZED = '1'; $env:FM3_LIVE = '1'
    Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
    Remove-Item env:FM3_MINIMIZED, env:FM3_LIVE
    Start-Sleep 20
    Tour-Conn
    if (-not (Tour-Expect mainmenu { Fm3 'press A 400' | Out-Null; Start-Sleep 5 } 8 'title')) { return $false }
    Tour-Press DOWN 1; Tour-Press A 4
    Tour-Press A 5
    for ($i = 0; $i -lt $ManuSteps; $i++) { Tour-Press RIGHT 1.0 }
    Tour-Press A 5
    for ($i = 0; $i -lt $CarSteps; $i++) { Fm3 'hold RIGHT' | Out-Null; Start-Sleep -Milliseconds 120; Fm3 'release RIGHT' | Out-Null; Start-Sleep 2 }
    if (-not (Tour-Expect assists { Tour-Press A 5 } 3 'assists')) { return $false }
    if (-not (Tour-Expect envselect { Tour-Press A 4 } 1 'envselect')) { return $false }
    $true
}
$booted = if ($ManuSteps -gt 0 -or $CarSteps -gt 0) { Start-CarBoot } else { Start-TourBoot @{ FM3_LIVE = '1' } }
if (-not $booted) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'boot route failed' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'pre-race menu not reached' }
Tour-Press A $After                            # past the countdown: the race runs, the car stands
# the in-car view: two presses of RB from the race's first view (-Views: cars whose view order differs; the ARX-02a 3)
for ($v = 0; $v -lt $Views; $v++) { Fm3 'press RB 500' | Out-Null; Start-Sleep 3 }
# -Variants "a:ENV=v;ENV2=v,b:ENV=v" (2026-12-01): several viewers one after another in this one boot (the game's state,
# e.g. its grid slot, stays the same), each picture named <Name>-<variant>_<x>-*.png
$vlist = if ($Variants) { $Variants -split ',(?=[A-Za-z0-9_-]+:)' } else { @(':') }
$baseName = $Name
foreach ($vv in $vlist) {
$vname, $venvs = $vv -split ':', 2
$vset = @(); foreach ($e in ($venvs -split ';')) { if ($e) { $k, $val = $e -split '=', 2; Set-Item "env:$k" $val; $vset += $k } }
$Name = if ($vname) { "$baseName-$vname" } else { $baseName }
$godot = "$g\Godot_v4.7.2-stable_win64_console.exe"
$liveOut = "$out\$Name-godot-raw.png"
Remove-Item $liveOut, "$liveOut.shot" -ErrorAction SilentlyContinue
$vargs = @('--path', "`"$g\frame-ir\godot`"", '-s', 'res://viewer/world_view.gd', '--', '--gltf', "`"$Gltf`"", '--lit',
    '--live', '7342', '--size', '1280x720', '--out', "`"$liveOut`"") + @($ViewerArgs -split ' ' | Where-Object { $_ })
$p = Start-Process ($godot -replace "_console", "") -ArgumentList $vargs -RedirectStandardOutput "$out\$Name-godot.log" `
    -RedirectStandardError "$out\$Name-godot.err.log" -PassThru -WindowStyle Normal
Start-Sleep 25
foreach ($x in ($Steps -split ',')) {
    Fm3 "stick l $x 0 -1" | Out-Null
    Start-Sleep 3
    $gameShot = "$out\$Name`_$x-game.png"
    Remove-Item $gameShot, $liveOut -ErrorAction SilentlyContinue
    Fm3 "shot $gameShot" | Out-Null
    New-Item -ItemType File "$liveOut.shot" | Out-Null
    for ($i = 0; $i -lt 60 -and -not (Test-Path $liveOut); $i++) { Start-Sleep 1 }
    Start-Sleep 1
    if (Test-Path $liveOut) { Move-Item $liveOut "$out\$Name`_$x-godot.png" -Force }
    $cargs = @($gameShot, "$out\$Name`_$x-godot.png", "$out\$Name`_$x-cmp.png", '1280')
    if ($Crop) { $cargs += @('--crop', $Crop) }
    $res = & $godot --headless --path "$g\frame-ir\godot" -s res://viewer/compare.gd -- @cargs 2>&1 | Select-String 'mean'
    "$Name stick $x : $($res.Line)"
}
Stop-Process -Id $p.Id -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process | Where-Object { $_.Name -like 'Godot*' -and $_.CommandLine -like '*world_view.gd*' -and $_.CommandLine -like '*--live*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
foreach ($k in $vset) { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
Start-Sleep 3
}
Fm3 'stick l 0 0 -1' | Out-Null
Stop-Process -Id $p.Id -ErrorAction SilentlyContinue
# (and a viewer it started again on the race's own track scene, _live_track: it kept the port, 2026-11-30)
Get-CimInstance Win32_Process | Where-Object { $_.Name -like 'Godot*' -and $_.CommandLine -like '*world_view.gd*' -and $_.CommandLine -like '*--live*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
