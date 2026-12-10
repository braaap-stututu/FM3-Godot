# Stage B: into a race and back out to the menus (2026-12-01; LIVE.md "Stage B": leaving a race was not tested). Boots FM3
# with stage B and the live stream (FM3_STAGE_B=1, FM3_LIVE=1) through the tour route, starts the live viewer on
# -Gltf, races Free Play environment -Index, then pauses, quits the race and goes on to the track select; at each step a
# picture of the game and of the viewer (<Out>\<step>-game.png / -godot.png) and the viewer's log. Run through
# tools\bg_run.ps1.  powershell -ExecutionPolicy Bypass -File frame-ir\tools\live\stageb_exit.ps1 -Index 16 -Gltf <abs>
param([int]$Index = 16, [string]$Gltf = '', [string]$Out = '', [int]$RaceSeconds = 0, [string]$StageB = '1', [switch]$Reverse, [switch]$Photo, [switch]$InProc, [string]$GodotExe = '', [string]$ViewerArgs = '', [string]$TracyCapture = '', [int]$PauseSeconds = 0, [switch]$InCar)
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
if (-not $Gltf) { $Gltf = "$g\frame-ir\out\world\roadatlanta.gltf" }
if (-not $Out) { $Out = "$g\frame-ir\out\live\stageb" }
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
Push-Location $r
. "$r\tools\tour.ps1" -Run "stageb_exit"
Pop-Location
$liveOut = "$Out\viewer.png"
$vargs = @('--path', "`"$g\frame-ir\godot`"", '-s', 'res://viewer/world_view.gd', '--', '--gltf', "`"$Gltf`"", '--lit',
    '--live', '7342', '--size', '1280x720', '--out', "`"$liveOut`"") + @($ViewerArgs -split ' ' | Where-Object { $_ })
# (-ViewerArgs: more viewer arguments, the last wins, e.g. '--triple <abs>\layout.json --size 2560x1440')
# (2026-12-10) A triple run opens exclusive fullscreen, as the viewer does on the user's real Eyefinity desktop (the
# hidden desktop kept the window windowed, hiding the triple's fullscreen path); FM3_TEST_WINDOWED=1 as before.
if ($ViewerArgs -match '--triple' -and $env:FM3_TEST_WINDOWED -ne '1' -and $ViewerArgs -notmatch 'fullscreen') { $vargs += '--exclusive-fullscreen' }
$env:FM3_FPS_LOG = '1'
if ($InProc) {
    # (-InProc, 2026-12-05: Godot inside the game's process, from the LibGodot DLL (play-godot.cmd FM3_GODOT_INPROC=1); its
    # log through --log-file, as there is no Godot process to redirect)
    $env:FM3_GODOT_INPROC = '1'
    if (-not $env:FM3_LIBGODOT) { $env:FM3_LIBGODOT = "$g\godot.windows.template_release.x86_64.dll" }  # (or another, e.g. godot_tracy.dll)
    # (FM3_GODOT_PRE: Godot's own options before the project's, e.g. '--render-thread separate', 2026-12-06)
    $env:FM3_GODOT_ARGS = "--log-file `"$Out\godot.log`" " + $(if ($env:FM3_GODOT_PRE) { "$env:FM3_GODOT_PRE " } else { '' }) + ($vargs -join ' ')
}
if (-not (Start-TourBoot @{ FM3_LIVE = '1'; FM3_STAGE_B = $StageB })) { Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force; throw 'boot route failed' }
$godot = if ($GodotExe) { $GodotExe } else { "$g\Godot_v4.7.2-stable_win64.exe" }
$p = if ($InProc) { $null } else { Start-Process $godot -ArgumentList $vargs -RedirectStandardOutput "$Out\godot.log" -RedirectStandardError "$Out\godot.err.log" -PassThru }
Start-Sleep 15
function Snap([string]$step) {
    Fm3 "shot $Out\$step-game.png" | Out-Null
    Remove-Item $liveOut -ErrorAction SilentlyContinue
    New-Item -ItemType File "$liveOut.shot" -Force | Out-Null
    for ($i = 0; $i -lt 30 -and -not (Test-Path $liveOut); $i++) { Start-Sleep 1 }
    if (Test-Path $liveOut) { Move-Item $liveOut "$Out\$step-godot.png" -Force; "step ${step} - both pictures" } else { "step ${step} - no viewer picture" }
}
Snap '0-envselect'
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
Snap '1-prerace'
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { 'pre-race menu not reached' }
Tour-Press A 20
Snap '2-race'
if ($Reverse) {
    # (2026-12-05, the user: "the HUD's rpm gauge went crunchy looking" backing into a wall: reverse from the grid into
    # what is behind, a picture each second)
    # (held from the start the car only stands: let go once it stands, then hold again: FM3 engages reverse)
    Fm3 'trigger l 255 1500' | Out-Null; Start-Sleep 2
    Fm3 'trigger l 255 9000' | Out-Null
    for ($k = 1; $k -le 8; $k++) { Start-Sleep 1; Snap "2r-reverse$k" }
}
if ($InCar) {
    # (-InCar, 2026-12-07: the in-car view (cockpit cam) for the racing seconds: RB twice from the race's default view, as
    # live_steer.ps1 does)
    # (2026-12-08: the game keeps its last camera across boots, so two presses landed on the chase view in about half the
    # boots: RB until the viewer's <out>.view reads 1 (world_view.gd writes it at each change of view), at most 8 presses)
    $vf = Join-Path $Out 'viewer.png.view'
    for ($k = 0; $k -lt 8; $k++) {
        Fm3 'press RB 500' | Out-Null; Start-Sleep 2
        if ((Test-Path $vf) -and (Get-Content $vf -Raw) -eq '1') { break }
    }
    Write-Host ("in-car view: " + $(if ((Test-Path $vf) -and (Get-Content $vf -Raw) -eq '1') { "yes after $($k + 1) presses" } else { 'NOT reached' }))
    Start-Sleep 1
    Snap '2i-incar'
}
if ($RaceSeconds -gt 0) {
    # (-RaceSeconds: the race runs that long first; the game's perf lines and the viewer's fps log cover it)
    $logp = "$r\out\run\fm3.log"; $b0 = (Get-Content $logp).Count
    if ($TracyCapture) {
        # (-TracyCapture <tracy-capture.exe>, 2026-12-05: a viewer built with Tracy (godot_tracy.dll): the racing seconds
        # recorded to <Out>\race.tracy; the client sends its backlog from the start too, so the race is the trace's
        # last -RaceSeconds)
        Start-Process $TracyCapture -ArgumentList "-o `"$Out\race.tracy`" -f -s $RaceSeconds" -RedirectStandardOutput "$Out\tracy-capture.log" -WindowStyle Hidden | Out-Null
    }
    Start-Sleep $RaceSeconds
    Snap '2b-racing'  # (2026-12-05: the cars moving: the wheels' spin, the HUD in motion)
    @(Get-Content $logp | Select-Object -Skip $b0 | Select-String 'perf lite') | ForEach-Object { $_.Line } | Set-Content "$Out\race-perf.txt"
}
if (-not (Tour-Expect menu { Tour-Press START 2 } 3 "$Index-pause")) { 'pause not reached' }
Snap '3-pause'
# (-PauseSeconds, 2026-12-07: the pause held, e.g. for the viewer's GPU attribution over a frozen frame)
if ($PauseSeconds -gt 0) { Start-Sleep $PauseSeconds; Snap '3b-pause-held' }
if ($Photo) {
    # (-Photo, 2026-12-05, the user: "the mountain is see-through" in photo mode: pause -> PHOTO MODE, two pictures (the
    # second after the camera turned up), then the race is left as it is and the game closed)
    Tour-Press DOWN 0.6; Tour-Press DOWN 0.6; Tour-Press A 6
    Snap '3p-photo'
    Fm3 'stick r 0 0.8 1500' | Out-Null; Start-Sleep 2
    Snap '3p-photo-up'
    Stop-Process -Id $p.Id -ErrorAction SilentlyContinue
    Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
    Start-Sleep 8
    Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    return
}
for ($i = 0; $i -lt 6; $i++) { Tour-Press DOWN 0.6 }
Tour-Press A 2; Tour-Press A 10                  # Quit race, confirm
Snap '4-postrace'
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-postrace")) { 'post-race menu not reached' }
if (-not (Tour-Expect trackselect { Tour-Press A 8 } 1 "$Index-continue")) { 'track select (after) not reached' }
Start-Sleep 5
Snap '5-trackselect'
if (-not (Tour-Expect envselect { Tour-Press B 3 } 2 "$Index-back")) { 'environment select (after) not reached' }
Start-Sleep 5
Snap '6-envselect'
Stop-Process -Id $p.Id -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process | Where-Object { $_.Name -like 'Godot*' -and $_.CommandLine -like '*world_view.gd*' -and $_.CommandLine -like '*--live*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
if ($env:FM3_GODOT_WINDOW -eq '1') {
    # (2026-12-05, one window: the game closes itself ~3 s after the Godot viewer is gone)
    $t_ = Get-Date
    while ((Get-Process fm3 -ErrorAction SilentlyContinue) -and ((Get-Date) - $t_).TotalSeconds -lt 12) { Start-Sleep 1 }
    "game after the viewer closed: $(if (Get-Process fm3 -ErrorAction SilentlyContinue) { 'still running' } else { "closed by itself in $([int]((Get-Date) - $t_).TotalSeconds) s" })"
}
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
