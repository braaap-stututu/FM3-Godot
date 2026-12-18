# Boot FM3 (hidden), Free Play: Ferrari 599 GTO (EVO port), race at environment -Env, record -Record s, camera shots.
param([int]$Env = 16, [int]$Record = 90, [string]$Out = 'G:\claude code projects\Godot\work\evo\race')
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
Step RIGHT 40 0.5; Step LEFT 13 1.0
Start-Sleep 2; Copy-Item (Tour-Shot 'car') "$Out\car.png"
if (-not (Tour-Expect assists { Tour-Press A 5 } 3 'assists')) { 'no assists'; Pop-Location; exit 3 }
if (-not (Tour-Expect envselect { Tour-Press A 4 } 1 'envselect')) { 'no envselect'; Pop-Location; exit 4 }
for ($i = 0; $i -lt $Env; $i++) { Tour-Press RIGHT 0.9 }
Tour-Press A 4; Tour-Press A 2; Start-Sleep 55
Tour-Press LB 1; Tour-Press A 20
Copy-Item (Tour-Shot 'race0') "$Out\race0.png"
& python 'G:\claude code projects\Godot\frame-ir\tools\live\car_record.py' --seconds $Record --out "$Out\cars.npz"
Copy-Item (Tour-Shot 'race1') "$Out\race1.png"
for ($v = 1; $v -le 5; $v++) { Fm3 'press RB 300' | Out-Null; Start-Sleep 3; Copy-Item (Tour-Shot "view$v") "$Out\view$v.png" }
Copy-Item $TourLog "$Out\fm3.log"
Get-Process fm3 -ErrorAction SilentlyContinue | ForEach-Object { $_.CloseMainWindow() | Out-Null }
Start-Sleep 10
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force
Pop-Location
'done'
