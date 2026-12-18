# Live mirror picture check on any Free Play environment (2026-11-24): boots FM3 (minimized, FM3_LIVE on) through the
# recomp's tour route (tools\tour.ps1: Free Play > Quick Race > Acura RSX Type-S > environment), starts the first layout,
# freezes the world during the countdown, starts world_view.gd --live on the track's capture-free scene beside it and
# compares the game's own picture with Godot's (compare.gd), as live_compare.ps1 does on the CrownJewel career grid.
#
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\live\live_track.ps1 -Index 3 -Gltf <abs>\out\world\catalunya.gltf
#       [-Name catalunya] [-FreezeAfter 8] [-ViewerArgs '...'] [-Variants "a:,b:FM3_X=0;FM3_Y=1"]
#
# -Variants (2026-12-02): A / B within one boot (boots differ by grid slot, so pictures from two runs do not compare):
# one frozen game picture, then one viewer per variant (name:ENV=v;ENV=v, "name:" = none) with that environment, each
# compared with the same game picture: <Name>-<variant>-{godot,cmp}.png and one compare line per variant.
#
# -Index: the environment (tour.ps1's list: 0 Amalfi Coast, 3 Catalunya, 7 Le Mans, ... 24 Twin Ring Motegi).
# Output: frame-ir\out\live\tracks\<Name>-{game,godot,cmp}.png and the compare line.
param([Parameter(Mandatory = $true)][int]$Index, [Parameter(Mandatory = $true)][string]$Gltf, [string]$Name = '',
    [double]$FreezeAfter = 8.0, [string]$ViewerArgs = '', [int]$Cameras = 0, [switch]$Liveries, [string]$Variants = '',
    [int]$LookBackAt = 0, [string]$GodotExe = '', [switch]$Probe, [switch]$Cabin)
# (-Cabin, 2026-12-12: the cabin shaders' own terms from the frozen game, shown as they are: <Name>-c1.png the light / 2, c2 the
# highlight, c3 the texture x its scale; ours: variants with FM3_POST_VIEW=2;FM3_CABIN_DBG=1 / 2 / 3; tools/research/cabin_terms.py)
# (-Probe, 2026-12-12: the frozen game's scene / 4 (<Name>-g6.png), its bloom (g7) and (0.1 - B) / (W - B) x 4 (g1) too, its
# final pass edited as tools/research/wtrack.ps1 does; ours: a variant with FM3_POST_VIEW=2 / 3)
# (-LookBackAt s, 2026-12-04: FM3_LOOK_BACK_AT, the right stick held down from s seconds after the first pad read: the
# grid camera looks back at the car's nose (a sun behind the start; 120 lands in the pre-race menu); the mirror follows)
$ErrorActionPreference = 'Continue'
# The game at the viewer's anti-aliasing (4x MSAA, 2026-11-26): the user's FSR 3 forces FM3's MSAA to 1x; set
# FM3_UPSCALER / FM3_MSAA / FM3_AA beforehand to compare another setting.
if (-not $env:FM3_UPSCALER) { $env:FM3_UPSCALER = 'off' }
if (-not $env:FM3_MSAA) { $env:FM3_MSAA = '4' }
if (-not $env:FM3_HUD) { $env:FM3_HUD = '0' }  # (the game's own HUD stays in its picture; ours would add a difference)
if (-not $env:FM3_EXPO_INSTANT) { $env:FM3_EXPO_INSTANT = '1' }  # (the viewer's exposure at its adapted state at once: the frozen game's is settled)
if (-not $env:FM3_AA) { $env:FM3_AA = 'off' }
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
if (-not $Name) { $Name = [IO.Path]::GetFileNameWithoutExtension($Gltf) }
$out = "$g\frame-ir\out\live\tracks"
New-Item -ItemType Directory -Force $out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
# (the tour's state checks run `python`: this session's PATH may lack it)
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
Push-Location $r
. "$r\tools\tour.ps1" -Run "live-$Name"
Pop-Location
$bootEnv = @{ FM3_LIVE = '1' }
if ($LookBackAt -gt 0) { $bootEnv['FM3_LOOK_BACK_AT'] = "$LookBackAt" }
if (-not (Start-TourBoot $bootEnv)) { Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }; throw 'boot route failed' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { throw 'track select not reached' }
Tour-Press A 2                                 # Go race: loading, then the pre-race menu over the fly-over
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { throw 'pre-race menu not reached' }
if ($env:LT_THROTTLE) {  # (2026-12-13: full throttle by the debug pad from 12 s on, LT_STEER the left stick's x: into a row of cones)
    Tour-Press A 12
    $ms_ = [int](($FreezeAfter - 12) * 1000)
    Fm3 "trigger r 1 $ms_" | Out-Null
    if ($env:LT_STEER) { Fm3 "stick l $($env:LT_STEER) 0 $ms_" | Out-Null }
    if ($env:LT_HIT) {  # (freeze LT_HIT seconds after the first loose object is hit: the game's log, FM3O)
        $l_ = "$r\out\run\fm3.log"; $e_ = (Get-Date).AddSeconds($FreezeAfter - 12)
        while ((Get-Date) -lt $e_ -and -not (Select-String $l_ -Pattern 'loose track objects moved by now' -Quiet)) { Start-Sleep -Milliseconds 50 }
        Start-Sleep -Milliseconds ([int](1000 * [double]$env:LT_HIT))
    }
    else { Start-Sleep ($FreezeAfter - 12) }
}
else { Tour-Press A $FreezeAfter }             # Start race; the car intro and countdown
if ($env:LT_MOVESHOT) { Fm3 "shot $out\$Name-move.png" | Out-Null }  # (the moving game's picture, a moment before: what stops with the world, the road's streaks)
Fm3 'env FM3_FREEZE_TIME 1' | Out-Null          # the world stops (frame_time.cpp)
Start-Sleep 2
for ($k = 0; $k -lt $Cameras; $k++) { Fm3 'press RB 500' | Out-Null; Start-Sleep 2 }
# the viewer beside it (once per variant; the game's picture once)
# (-GodotExe, 2026-12-05: another viewer program, e.g. Godot_libhost.exe with our Godot build and its FM3Live module)
# (2026-12-18: our build by default when it is there, as the user plays (play-godot.cmd): the stock exe has no FM3Cabin, its
# cockpit falls back to COCKPIT_MODE 3 (the RSX's roof 4 where the game's is 15); FM3_STOCK_GODOT=1 the stock exe)
$godot = if ($GodotExe) { $GodotExe } elseif ((Test-Path "$g\Godot_libhost.exe") -and $env:FM3_STOCK_GODOT -ne '1') { "$g\Godot_libhost.exe" } else { "$g\Godot_v4.7.2-stable_win64_console.exe" }
$cmpExe = "$g\Godot_v4.7.2-stable_win64_console.exe"  # (compare.gd: the stock exe, quiet on stderr)
$gameShot = "$out\$Name-game.png"
Remove-Item $gameShot -ErrorAction SilentlyContinue
$vlist = if ($Variants) { $Variants -split ',(?=[A-Za-z0-9_-]+:)' } else { @('') }
foreach ($v in $vlist) {
    $vn, $venv = if ($v) { $v -split ':', 2 } else { '', '' }
    $tag = if ($vn) { "$Name-$vn" } else { $Name }
    $set = @()
    foreach ($e in ($venv -split ';')) { if ($e) { $k_, $val_ = $e -split '=', 2; Set-Item "env:$k_" $val_; $set += $k_ } }
    $liveOut = "$out\$tag-godot-raw.png"
    Remove-Item $liveOut, "$liveOut.shot", "$out\$tag-godot.png", "$out\$tag-cmp.png" -ErrorAction SilentlyContinue  # (no stale picture: a viewer that failed to start once left the last run's to be compared)
    $vargs = @('--path', "`"$g\frame-ir\godot`"", '-s', 'res://viewer/world_view.gd', '--', '--gltf', "`"$(if ($env:LT_GLTF) { $env:LT_GLTF } else { $Gltf })`"", '--lit',
        '--live', '7342', '--size', '1280x720', '--out', "`"$liveOut`"") + @($ViewerArgs -split ' ' | Where-Object { $_ })
    $p = Start-Process ($godot -replace "_console", "") -ArgumentList $vargs -RedirectStandardOutput "$out\$tag-godot.log" `
        -RedirectStandardError "$out\$tag-godot.err.log" -PassThru -WindowStyle Normal
    Start-Sleep $(if ($env:LT_WAIT) { [int]$env:LT_WAIT } else { 25 })
    if ($Liveries) {
        # (2026-11-30: this race's liveries (e.g. the Free Play RSX's windscreen banner) from the frozen game, named by the
        # viewer's log (its FM3N cars), keyed car + colour; the viewer polls the folder and applies them before the shot)
        $db = (Resolve-Path "$g\..\FM3-files\game\Media\DB\gamedb.slt").Path
        & python "$g\frame-ir\tools\live_liveries.py" "$r\out\run" $db "$g\frame-ir\out\cars\live_liveries" "$out\$tag-godot.log" 2>&1 | Select-Object -Last 2
        Start-Sleep 6
    }
    if (-not (Test-Path $gameShot)) {
        Fm3 "shot $gameShot" | Out-Null
        if ($Cabin) {
            Fm3 'switch REGPU_NO_GAMMA 1' | Out-Null
            Fm3 'ps 5b7efac9b0c87a00 float4(TFetch2D(0, float3(input.o[0].x, input.o[0].y, input.o[0].x), false, 0.0, float2(0.0, 0.0)).xyz * 0.25, 1)' | Out-Null
            $sh = @{ '09716012e9f6b3e1' = 'r0.yzw', 'r0.xxx', 'r3.xyz'; 'c57d203533c379bb' = 'r0.yzw', 'r0.xxx', 'r3.xyz'
                '5741ce5e395f6fb6' = 'r0.xyz', 'r1.www', 'r2.xyz'; '1074f157fdbf9db8' = 'r0.xyz', 'r1.www', 'r2.xyz'
                '3bb8846d34e89025' = 'r0.xyz', 'r0.xyz * 0', 'pc[0].xyz'; '417907f8a8ea8a43' = 'r1.xyz', 'r0.xyz * 0', 'r0.yzw' }
            foreach ($t_ in 0, 1, 2) {
                foreach ($h_ in $sh.Keys) { Fm3 "ps $h_ float4(($($sh[$h_][$t_])) * $(2, 4, 4 | Select-Object -Index $t_), 1)" | Out-Null; Start-Sleep -Milliseconds 300 }
                Start-Sleep 8
                Fm3 "shot $out\$Name-c$($t_ + 1).png" | Out-Null; Start-Sleep 1
            }
            foreach ($h_ in $sh.Keys) { Fm3 "ps $h_" | Out-Null }
            Fm3 'ps 5b7efac9b0c87a00' | Out-Null
            Fm3 'switch REGPU_NO_GAMMA 0' | Out-Null
            Start-Sleep 4
        }
        if ($Probe) {
            Start-Sleep 2
            Fm3 'switch REGPU_NO_GAMMA 1' | Out-Null
            $expr = @{ '1' = 'float4(input.o[1].yyy * 4.0, 1)'
                '6' = 'float4(TFetch2D(0, float3(input.o[0].x, input.o[0].y, input.o[0].x), false, 0.0, float2(0.0, 0.0)).xyz * 0.25, 1)'
                '7' = 'float4(TFetch2D(4, float3(input.o[0].x, input.o[0].y, input.o[0].x), false, 0.0, float2(0.0, 0.0)).xyz, 1)' }
            foreach ($m_ in '6', '7', '1') {
                Fm3 "ps 5b7efac9b0c87a00 $($expr[$m_])" | Out-Null; Start-Sleep 6
                Fm3 "shot $out\$Name-g$m_.png" | Out-Null; Start-Sleep 1
            }
            # (the luminance pass's own state, g8: through W the value 0.35 = the last frame's L is NaN, 0.25 = this frame's
            # mean is, 0.15 = neither; 2026-12-12: a boot's exposure stuck at its brightest)
            $bad = { param($x) "((asuint($x) & 0x7fffffffu) > 0x7f800000u)" }
            $pl = 'TFetch2D(1, float3(0.5, 0.5, 0.5), false, 0.0, float2(0.0, 0.0)).x'
            Fm3 "ps 4a17014edfabf5f0 (($(& $bad $pl) || abs($pl - 0.35) < 0.001) ? 0.35 : (($(& $bad '(r0.x + r0.y)') || abs($pl - 0.25) < 0.001) ? 0.25 : 0.15)).xxxx" | Out-Null; Start-Sleep 4
            Fm3 "shot $out\$Name-g8.png" | Out-Null; Start-Sleep 1
            # (this frame's fresh mean m itself, g9: L = 0.1 + 0.3 m keeps it inside every track's limits)
            Fm3 'ps 4a17014edfabf5f0 (0.1 + 0.3 * clamp(r0.x + r0.y, -0.2, 1.2)).xxxx' | Out-Null; Start-Sleep 3
            Fm3 "shot $out\$Name-g9.png" | Out-Null; Start-Sleep 1
            Fm3 'ps 4a17014edfabf5f0' | Out-Null
            Fm3 'ps 5b7efac9b0c87a00' | Out-Null
            Fm3 'switch REGPU_NO_GAMMA 0' | Out-Null
            Start-Sleep 4
        }
    }
    New-Item -ItemType File "$liveOut.shot" | Out-Null
    for ($i = 0; $i -lt 60 -and -not (Test-Path $liveOut); $i++) { Start-Sleep 1 }
    Start-Sleep 1
    if (Test-Path $liveOut) { Copy-Item $liveOut "$out\$tag-godot.png" -Force }
    $res = & $cmpExe --headless --path "$g\frame-ir\godot" -s res://viewer/compare.gd -- $gameShot "$out\$tag-godot.png" "$out\$tag-cmp.png" 1280 --half-pixel 2>&1 |
        Select-String 'mean'
    "$tag : $($res.Line)"
    Stop-Process -Id $p.Id -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process | Where-Object { $_.Name -like 'Godot*' -and $_.CommandLine -like '*world_view.gd*' -and $_.CommandLine -like '*--live*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep 2
    foreach ($k_ in $set) { Remove-Item "env:$k_" -ErrorAction SilentlyContinue }
}
# (and a viewer it started again on the race's own track scene, _live_track: it kept the port, 2026-11-30)
Get-CimInstance Win32_Process | Where-Object { $_.Name -like 'Godot*' -and $_.CommandLine -like '*world_view.gd*' -and $_.CommandLine -like '*--live*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
