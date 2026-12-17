# A track in the game itself (2026-12-17): boots FM3's test grid (FM3_GRID_TEST, the CrownJewel career race) with the
# race AI driving the player's car (FM3_AI_PLAYER), lets the race run -Seconds, records every car's matrix from the live
# stream (car_record.py) and keeps the game's log with the files it opened (FM3_TRACE_FILES: the mods: lines show
# which replaced files were read). For checking an import's collision / AI line / grid put in through a mod variant
# (-Env 'FM3_MOD_IMPTRACK=<variant>'; tools/import_ingame.py builds the mod).
#   & .\tools\bg_run.ps1 -Priority belownormal -Cmd 'powershell -ExecutionPolicy Bypass -File tools\live\ingame_drive.ps1 -Out work\ingame\<name> [-Seconds 90]' -Env 'FM3_MOD_IMPTRACK=x'
# Output: <Out>\cars.npz, <Out>\fm3.log, <Out>\summary.txt (written by tools/ingame_check.py if -Check is given).
param([Parameter(Mandatory = $true)][string]$Out, [double]$Seconds = 90, [double]$Settle = 2)
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
$log = "$r\out\run\fm3.log"; $t0 = Get-Date
$env:FM3_GRID_TEST = '1'; $env:FM3_MINIMIZED = '1'; $env:FM3_LIVE = '1'; $env:FM3_AI_PLAYER = '1'; $env:FM3_TRACE_FILES = '1'
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
$frozen = $false
while (((Get-Date) - $t0).TotalSeconds -lt 240) {
    Start-Sleep 3
    if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $t0 -and ((Get-Content $log -Raw) -match 'grid test: frozen')) { $frozen = $true; break }
}
foreach ($v in 'FM3_GRID_TEST', 'FM3_MINIMIZED', 'FM3_LIVE', 'FM3_AI_PLAYER', 'FM3_TRACE_FILES') { Set-Item "Env:$v" '' }
if (-not $frozen) {
    Copy-Item $log "$Out\fm3.log" -ErrorAction SilentlyContinue
    Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force
    throw 'no grid (see fm3.log)'
}
# the grid, frozen: a short recording first (where every car stands), then the race
$py = "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe"
& $py "$g\frame-ir\tools\live\car_record.py" --seconds $Settle --out "$Out\grid.npz"
. "$r\tools\fm3ctl.ps1"
Fm3 'env FM3_FREEZE_TIME 0' | Out-Null
& $py "$g\frame-ir\tools\live\car_record.py" --seconds $Seconds --out "$Out\cars.npz"
Copy-Item $log "$Out\fm3.log" -ErrorAction SilentlyContinue
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 10
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Copy-Item $log "$Out\fm3.log" -ErrorAction SilentlyContinue
"done"
