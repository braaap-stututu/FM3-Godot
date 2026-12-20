# One race in the game's own window with Godot inside it (as it is played), hidden through tools\bg_run.ps1 or on the real
# screen (2026-12-20, for the frame log): boots, Free Play environment -Index, the in-car view, the AI drives -Seconds, closes.
# No pictures during the race (each saved one is a ~0.5 s stall). The viewer's and the game's switches: the environment.
#   bg_run.ps1 -Cmd 'powershell -ExecutionPolicy Bypass -File ...\stageb_race.ps1 -Out <dir> -Seconds 60' -Env 'FM3_FRAME_LOG=<csv>;FM3_AI_PLAYER=1'
param([int]$Index = 2, [string]$Gltf = '', [string]$Out = '', [int]$Seconds = 60, [string]$ViewerArgs = '--size 2560x1440', [switch]$Cycle, [switch]$Show)
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
if (-not $Gltf) { $Gltf = "$g\frame-ir\out\world\crownjewel.gltf" }
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path  # (absolute: the viewer runs in FM3's folder, a relative --log-file was lost, 2026-12-20)
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
Push-Location $r; . "$r\tools\tour.ps1" -Run 'stageb_race'; Pop-Location
$env:FM3_FPS_LOG = '1'; $env:FM3_AI_PLAYER = '1'; $env:FM3_MOD_PFP3 = 'off'; $env:FM3_GODOT_INPROC = '1'
if (-not $env:FM3_LIBGODOT) { $env:FM3_LIBGODOT = "$g\godot.windows.template_release.x86_64.dll" }
$liveOut = "$Out\viewer.png"
Remove-Item "$liveOut.view" -ErrorAction SilentlyContinue
# (FM3_GODOT_PRE: Godot's own options before the project's, e.g. '--render-thread separate', as stageb_exit.ps1; 2026-12-20)
$env:FM3_GODOT_ARGS = "--log-file `"$Out\godot.log`" $(if ($env:FM3_GODOT_PRE) { "$env:FM3_GODOT_PRE " } else { '' })--path `"$g\frame-ir\godot`" -s res://viewer/world_view.gd -- --gltf `"$Gltf`" --lit --live 7342 --out `"$liveOut`" $ViewerArgs"
if (-not (Start-TourBoot @{ FM3_LIVE = '1'; FM3_STAGE_B = '1' })) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'boot route failed' }
Start-Sleep 10
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 'trackselect')) { 'track select not reached' }
Tour-Press A 2; Start-Sleep 60
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 'prerace')) { 'pre-race menu not reached' }
if ($Show) {
    # (-Show, a real-screen check the user asked for: the game's window restored and maximized on their desktop for the race)
    Add-Type -Namespace W -Name U -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c); [DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);'
    $h = (Get-Process fm3).MainWindowHandle
    [W.U]::ShowWindow($h, 3) | Out-Null; [W.U]::SetForegroundWindow($h) | Out-Null
}
Tour-Press A 12
if (-not $Cycle) {
    for ($k = 0; $k -lt 8; $k++) {
        if ((Test-Path "$liveOut.view") -and (Get-Content "$liveOut.view" -Raw) -eq '1') { break }
        Fm3 'press RB 500' | Out-Null; Start-Sleep 2
    }
    "in-car: $((Test-Path "$liveOut.view") -and (Get-Content "$liveOut.view" -Raw) -eq '1')"
}
# (-Cycle: the next view every 7 s (RB): every driving view and its cut in one log)
if ($Cycle) { $end = (Get-Date).AddSeconds($Seconds); while ((Get-Date) -lt $end) { Start-Sleep 7; Fm3 'press RB 300' | Out-Null } } else { Start-Sleep $Seconds }
$p = Get-Process fm3 -ErrorAction SilentlyContinue
$p | ForEach-Object { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
$p | Where-Object { -not $_.HasExited } | Stop-Process -Force -ErrorAction SilentlyContinue
'race done'
