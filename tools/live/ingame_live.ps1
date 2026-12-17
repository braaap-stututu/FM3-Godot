# An import raced in FM3 itself, watched in Godot (2026-12-17, IMPORT-INGAME.md): boots the test grid with an import's
# mod variant (FM3_MOD_IMPTRACK) and the race AI driving the player, starts the live viewer on the import's own scene
# (FM3_FOLLOW_TRACK=0: the game reports CrownJewel, the viewer stays on the import), and saves the viewer's picture
# -Shots times during the race (and the game's own, which draws the replaced track's models), then closes both.
#   & .\tools\bg_run.ps1 -Priority belownormal -Env 'FM3_MOD_IMPTRACK=hockenheim;FM3_MOD_PFP3=off;FM3_PROFILE=imptest' -Cmd 'powershell -ExecutionPolicy Bypass -File tools\live\ingame_live.ps1 -Gltf <abs>\out\imports\world\fm4_hockenheim.gltf -Name hockenheim'
# Output: frame-ir\out\live\ingame\<Name>-<k>-godot.png / -game.png
param([Parameter(Mandatory = $true)][string]$Gltf, [Parameter(Mandatory = $true)][string]$Name, [int]$Shots = 4,
    [double]$Every = 12, [double]$First = 8, [string]$ViewerArgs = '')
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
$out = "$g\frame-ir\out\live\ingame"
New-Item -ItemType Directory -Force $out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$log = "$r\out\run\fm3.log"; $t0 = Get-Date
$env:FM3_GRID_TEST = '1'; $env:FM3_MINIMIZED = '1'; $env:FM3_LIVE = '1'; $env:FM3_AI_PLAYER = '1'
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
$frozen = $false
while (((Get-Date) - $t0).TotalSeconds -lt 240) {
    Start-Sleep 3
    if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $t0 -and ((Get-Content $log -Raw) -match 'grid test: frozen')) { $frozen = $true; break }
}
foreach ($v in 'FM3_GRID_TEST', 'FM3_MINIMIZED', 'FM3_AI_PLAYER') { Set-Item "Env:$v" '' }
if (-not $frozen) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'no grid (see fm3.log)' }
$godot = "$g\Godot_v4.7.2-stable_win64.exe"
$liveOut = "$out\$Name-live.png"
$env:FM3_FOLLOW_TRACK = '0'
$vargs = @('--path', "`"$g\frame-ir\godot`"", '-s', 'res://viewer/world_view.gd', '--', '--gltf', "`"$Gltf`"", '--lit',
    '--live', '7342', '--size', '1600x900', '--out', "`"$liveOut`"") + @($ViewerArgs -split ' ' | Where-Object { $_ })
$p = Start-Process $godot -ArgumentList $vargs -RedirectStandardOutput "$out\$Name-godot.log" `
    -RedirectStandardError "$out\$Name-godot.err.log" -PassThru -WindowStyle Normal
Start-Sleep 25
. "$r\tools\fm3ctl.ps1"
Fm3 'env FM3_FREEZE_TIME 0' | Out-Null
Start-Sleep $First
for ($k = 0; $k -lt $Shots; $k++) {
    Remove-Item $liveOut -ErrorAction SilentlyContinue
    New-Item -ItemType File "$liveOut.shot" -Force | Out-Null
    for ($i = 0; $i -lt 80 -and -not (Test-Path $liveOut); $i++) { Start-Sleep -Milliseconds 250 }
    if (Test-Path $liveOut) { Copy-Item $liveOut "$out\$Name-$k-godot.png" -Force }
    Save-Fm3Shot "ingame-$Name-$k.png" | Out-Null
    if (Test-Path "$r\out\shots\ingame-$Name-$k.png") { Copy-Item "$r\out\shots\ingame-$Name-$k.png" "$out\$Name-$k-game.png" -Force }
    Start-Sleep $Every
}
Stop-Process -Id $p.Id -ErrorAction SilentlyContinue
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 10
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
"done"
