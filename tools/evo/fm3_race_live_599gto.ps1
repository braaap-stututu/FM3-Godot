# Boot FM3 (hidden), Free Play: Ferrari 599 GTO (EVO port), race at environment -Env with Godot's live viewer beside it;
# game + Godot pictures in the chase views (the booth's baked vinyls and FM4 materials on the car in the race view).
param([int]$Left = 13, [int]$Env = 16, [string]$Gltf = 'G:\claude code projects\Godot\frame-ir\out\world\newyork.gltf', [string]$Out = 'G:\claude code projects\Godot\work\evo\racelive')
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Force $Out | Out-Null
Push-Location 'G:\claude code projects\FM3-ReGPU recomp'
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
. .\tools\tour.ps1 -Run evorace
if (Get-Process fm3 -ErrorAction SilentlyContinue) { 'fm3 running'; Pop-Location; exit 1 }
$env:FM3_MINIMIZED = '1'; $env:FM3_MOD_PFP3 = 'off'; $env:FM3_AI_PLAYER = '1'; $env:FM3_LIVE = '1'
Start-Process cmd.exe "/c `"$TourRoot\play.cmd`"" -WindowStyle Hidden
'FM3_MINIMIZED','FM3_MOD_PFP3','FM3_AI_PLAYER','FM3_LIVE' | ForEach-Object { Remove-Item "env:$_" }
Start-Sleep 20; Tour-Conn
if (-not (Tour-Expect mainmenu { Fm3 'press A 400' | Out-Null; Start-Sleep 5 } 8 'title')) { 'no main menu'; Pop-Location; exit 2 }
Tour-Press DOWN 1; Tour-Press A 4; Tour-Press A 5
function Step([string]$b, [int]$n, [double]$gap) { for ($i = 0; $i -lt $n; $i++) { Fm3 "hold $b" | Out-Null; Start-Sleep -Milliseconds 120; Fm3 "release $b" | Out-Null; Start-Sleep -Milliseconds ([int]($gap*1000)) } }
Step RIGHT 18 1.0; Tour-Press A 4
Step RIGHT 40 0.5; Step LEFT $Left 1.0
Start-Sleep 2; Copy-Item (Tour-Shot 'car') "$Out\car.png"
if (-not (Tour-Expect assists { Tour-Press A 5 } 3 'assists')) { 'no assists'; Pop-Location; exit 3 }
if (-not (Tour-Expect envselect { Tour-Press A 4 } 1 'envselect')) { 'no envselect'; Pop-Location; exit 4 }
for ($i = 0; $i -lt $Env; $i++) { Tour-Press RIGHT 0.9 }
Tour-Press A 4; Tour-Press A 2
# Godot's live viewer (as tools/live/live_compare.ps1 starts it)
$g = 'G:\claude code projects\Godot'
$liveOut = "$Out\godot_live.png"
$env:FM3_FOLLOW_TRACK = '0'
$vargs = @('--path', "`"$g\frame-ir\godot`"", '-s', 'res://viewer/world_view.gd', '--', '--gltf', "`"$Gltf`"", '--lit', '--live', '7342', '--size', '1280x720', '--out', "`"$liveOut`"")
$gp = Start-Process "$g\Godot_v4.7.2-stable_win64.exe" -ArgumentList $vargs -RedirectStandardOutput "$Out\godot.log" -RedirectStandardError "$Out\godot.err.log" -PassThru -WindowStyle Normal
Start-Sleep 55
Tour-Press LB 1; Tour-Press A 20
function Pair([string]$name) {
    Remove-Item $liveOut -ErrorAction SilentlyContinue
    New-Item -ItemType File "$liveOut.shot" -Force | Out-Null
    for ($i = 0; $i -lt 80 -and -not (Test-Path $liveOut); $i++) { Start-Sleep -Milliseconds 250 }
    if (Test-Path $liveOut) { Copy-Item $liveOut "$Out\$name-godot.png" -Force }
    Copy-Item (Tour-Shot "$name-game") "$Out\$name-game.png"
}
Start-Sleep 8
# the game's liveries (AI race cars' and the player's) as the live viewer reads them (tools/live/live_track.ps1's way)
$db = (Resolve-Path "$g\..\FM3-files\game\Media\DB\gamedb.slt").Path
& python "$g\frame-ir\tools\live_liveries.py" 'G:\claude code projects\FM3-ReGPU recomp\out\run' $db "$g\frame-ir\out\cars\live_liveries" "$Out\godot.log" 2>&1 | Select-Object -Last 2
Start-Sleep 6
Pair 'view0'
for ($v = 1; $v -le 3; $v++) { Fm3 'press RB 300' | Out-Null; Start-Sleep 3; Pair "view$v" }
Stop-Process -Id $gp.Id -Force -ErrorAction SilentlyContinue
Copy-Item $TourLog "$Out\fm3.log"
Get-Process fm3 -ErrorAction SilentlyContinue | ForEach-Object { $_.CloseMainWindow() | Out-Null }
Start-Sleep 10
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force
Pop-Location
'done'
