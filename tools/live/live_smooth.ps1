# Live mirror smoothness test (LIVE.md "Smoothness"): boots FM3's test grid with the race AI driving the player's car
# too (FM3_GRID_TEST + FM3_AI_PLAYER, minimized, FM3_LIVE on), starts world_view.gd --live beside it (logging what it
# shows), lets the race run, then closes both. Analyse with tools\live_smoothness.py [--window 10] <csv>.
#
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\live\live_smooth.ps1 [-Seconds 60] [-Tag name]
#       [-ViewerArgs '--live-raw'] [-GameEnv 'FM3_X=1;FM3_Y=2'] [-NoGodot] [-GodotExe <exe>]
#
# -GodotExe: another viewer program (2026-12-05: Godot_libhost.exe, the viewer from Godot built as a library); the
# official Godot_v4.7.2-stable_win64.exe by default. Each second of the race the viewer's CPU (cores busy), private
# memory, video memory and 3D engine load are sampled: <Tag>-load.csv and a summary line.
#
# -NoGodot records the stream itself instead (tools\live_record.py: packet timing, camera/car pairing).
# Output: frame-ir\out\live\smooth\<Tag>.csv and godot-<Tag>.log. The game must be closed first; the monitor awake.
param([switch]$NoGodot, [string]$GameEnv = '', [string]$ViewerArgs = '', [string]$Tag = 'interp', [int]$Seconds = 16, [string]$Gltf = '', [int]$Cameras = 0, [string]$GodotExe = '')
$ErrorActionPreference = 'Stop'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path          # the Godot folder
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path         # the FM3 repo beside it
$py = (Get-Command python -ErrorAction SilentlyContinue).Source
if ((-not $py -or $py -like '*WindowsApps*') -and (Test-Path "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe")) { $py = "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe" }
$out = "$g\frame-ir\out\live\smooth"
New-Item -ItemType Directory -Force $out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$log = "$r\out\run\fm3.log"
$t0 = Get-Date
$env:FM3_GRID_TEST = '1'; $env:FM3_MINIMIZED = '1'; $env:FM3_LIVE = '1'; $env:FM3_AI_PLAYER = '1'
foreach ($kv in ($GameEnv -split ';' | Where-Object { $_ })) { $k, $v = $kv -split '=', 2; Set-Item "env:$k" $v; "game env $k=$v" }
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
$frozen = $false
while (((Get-Date) - $t0).TotalSeconds -lt 180) {
    Start-Sleep 3
    if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $t0 -and ((Get-Content $log -Raw) -match 'grid test: frozen')) { $frozen = $true; break }
    if (((Get-Date) - $t0).TotalSeconds -gt 15 -and -not (Get-Process fm3 -ErrorAction SilentlyContinue)) { break }
}
if (-not $frozen) { throw "the grid did not freeze (see $log; a sleeping monitor makes Vulkan fail at start)" }
. "$r\tools\fm3ctl.ps1"
$p = $null
if (-not $NoGodot) {
    $glog = "$out\godot-$Tag.log"
    $vargs = @('--path', "`"$g\frame-ir\godot`"", '-s', 'res://viewer/world_view.gd', '--', '--gltf',
        "`"$(if ($Gltf) { $Gltf } else { "$g\frame-ir\out\world\ladera.gltf" })`"", '--lit', '--live', '7342', '--size', '1280x720', '--live-log', "`"$out\$Tag.csv`"") +
        @($ViewerArgs -split ' ' | Where-Object { $_ })
    $exe_ = if ($GodotExe) { $GodotExe } else { "$g\Godot_v4.7.2-stable_win64.exe" }
    $p = Start-Process $exe_ -ArgumentList $vargs -RedirectStandardOutput $glog -PassThru -WindowStyle Normal
    for ($i = 0; $i -lt 90 -and -not (Select-String -Path $glog -Pattern 'meshes attached' -Quiet -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 }
}
# -Cameras N: press RB N times on the grid first (2 = the in-car view)
for ($k = 0; $k -lt $Cameras; $k++) { Fm3 'press RB 500' | Out-Null; Start-Sleep 2 }
Fm3 'env FM3_FREEZE_TIME 0' | Out-Null
Start-Sleep 4
if ($NoGodot) {
    & $py "$g\frame-ir\tools\live_record.py" --seconds ([Math]::Max(1, $Seconds - 4))
} else {
    # (the viewer's load each second: CPU time / wall = cores busy, private bytes, dedicated video memory, 3D engine %)
    $loadCsv = "$out\$Tag-load.csv"
    "t,cores_busy,private_mb,vram_mb,gpu3d_pct" | Set-Content $loadCsv
    $vp = Get-Process -Id $p.Id -ErrorAction SilentlyContinue
    $cpu0 = $vp.TotalProcessorTime.TotalSeconds; $w0 = Get-Date; $tEnd = (Get-Date).AddSeconds([Math]::Max(1, $Seconds - 4))
    $rows = @()
    while ((Get-Date) -lt $tEnd -and $vp -and -not $vp.HasExited) {
        Start-Sleep -Milliseconds 700
        $c = $null
        try { $c = Get-Counter -Counter @("\GPU Process Memory(pid_$($p.Id)*)\Dedicated Usage", "\GPU Engine(pid_$($p.Id)*engtype_3D)\Utilization Percentage") -ErrorAction Stop } catch {}
        $vp.Refresh()
        $cpu1 = $vp.TotalProcessorTime.TotalSeconds; $w1 = Get-Date
        $busy = ($cpu1 - $cpu0) / [Math]::Max(0.001, ($w1 - $w0).TotalSeconds); $cpu0 = $cpu1; $w0 = $w1
        $vram = 0; $g3d = 0
        if ($c) {
            foreach ($sm in $c.CounterSamples) {
                if ($sm.Path -like '*dedicated usage') { $vram += $sm.CookedValue } elseif ($sm.Path -like '*utilization percentage') { $g3d += $sm.CookedValue }
            }
        }
        $row = [pscustomobject]@{ busy = $busy; priv = $vp.PrivateMemorySize64 / 1MB; vram = $vram / 1MB; g3d = $g3d }
        $rows += $row
        "{0:F1},{1:F2},{2:F0},{3:F0},{4:F1}" -f ($w1 - $t0).TotalSeconds, $row.busy, $row.priv, $row.vram, $row.g3d | Add-Content $loadCsv
    }
    if ($rows.Count) {
        $ab = $rows | Measure-Object -Property busy -Average -Maximum
        "viewer load over $($rows.Count) samples: cores busy {0:F2} avg / {1:F2} max, private {2:F0} MB max, video memory {3:F0} MB max, 3D engine {4:F0} % avg" -f `
            $ab.Average, $ab.Maximum, ($rows | Measure-Object -Property priv -Maximum).Maximum, ($rows | Measure-Object -Property vram -Maximum).Maximum, ($rows | Measure-Object -Property g3d -Average).Average
    }
    Select-String -Path $glog -Pattern 'viewer \d+ fps' | Select-Object -Last 3 | ForEach-Object { $_.Line -replace '.*\(', '(' }
}
"game status: $(Fm3 'status')"
if ($p) { Stop-Process -Id $p.Id -ErrorAction SilentlyContinue }
# (and a viewer it started again on the race's own track scene, _live_track: it kept the port, 2026-11-30)
Get-CimInstance Win32_Process | Where-Object { $_.Name -like 'Godot*' -and $_.CommandLine -like '*world_view.gd*' -and $_.CommandLine -like '*--live*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-Process fm3 -ErrorAction SilentlyContinue | ForEach-Object { $_.CloseMainWindow() | Out-Null }
Start-Sleep 6
# (on bg_run's hidden desktop CloseMainWindow does not reach the game's window: it stayed up, 2026-11-30; as
# live_compare.ps1, stop it after the wait)
Start-Sleep 6
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
if (-not $NoGodot) { & $py "$g\frame-ir\tools\live_smoothness.py" --window 10 "$out\$Tag.csv" }
