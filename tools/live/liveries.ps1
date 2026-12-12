# The cars' liveries (custom paint) from the running game into out\cars\live_liveries (2026-11-30; LIVE.md
# "Liveries"): boots FM3's frozen test grid (minimized), runs tools\live_liveries.py on it, closes the game. Needed once
# per PC / save (the player's own paint: the CR-X is yellow on the user's saves, red in the database); the viewer
# polls the folder. Run through tools\bg_run.ps1 (hidden desktop).
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\live\liveries.ps1 [-ViewerLog <a viewer log naming the cars>]
# -Player: the car the test grid's player drives, its paint marked as the player's own (not for AI cars of that model)
param([string]$ViewerLog = '', [string]$Player = 'hon_crxsi_91')
$env:FM3_LIVERY_PLAYER = $Player
$ErrorActionPreference = 'Continue'
$fi = (Resolve-Path "$PSScriptRoot\..\..").Path
$r = (Resolve-Path "$fi\..\..\FM3-ReGPU recomp").Path
$db = (Resolve-Path "$fi\..\..\FM3-files\game\Media\DB\gamedb.slt").Path
if (-not $ViewerLog) { $ViewerLog = "$fi\out\live\compare\godot.log" }
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$log = "$r\out\run\fm3.log"; $t0 = Get-Date
$env:FM3_GRID_TEST = '1'; $env:FM3_MINIMIZED = '1'; $env:FM3_HUD = '0'
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
$frozen = $false
while (((Get-Date) - $t0).TotalSeconds -lt 180) { Start-Sleep 3; if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $t0 -and ((Get-Content $log -Raw) -match 'grid test: frozen')) { $frozen = $true; break } }
foreach ($v in 'FM3_GRID_TEST', 'FM3_MINIMIZED', 'FM3_HUD') { Set-Item "Env:$v" '' }
if ($frozen) {
    Start-Sleep 5
    $args_ = @("$fi\tools\live_liveries.py", "$r\out\run", $db, "$fi\out\cars\live_liveries")
    if (Test-Path $ViewerLog) { $args_ += $ViewerLog }
    & python @args_
} else { "the grid did not freeze (see $log)" }
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
