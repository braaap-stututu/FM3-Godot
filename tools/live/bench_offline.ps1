# Offline viewer benchmark (2026-12-05): a fixed view of a scene, no game running, N frames after 60 warm-up frames
# (world_view.gd --bench), once per variant; repeats agree within ~0.5 %, so it separates engine-level changes (builds,
# MSAA, shadows) that live runs (+-15 % between boots) cannot. Run through tools\bg_run.ps1.
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\live\bench_offline.ps1 -Variants "exe|<exe>|","dll|<exe>|--msaa 2" [-Triple] [-Repeat 2]
# A variant: name|viewer program|extra viewer arguments|ENV=v;ENV2=v (program empty: the official 4.7.2 exe).
param([string[]]$Variants = @('exe||'), [string]$Gltf = '', [switch]$Triple, [int]$Repeat = 1, [int]$Frames = 600,
    [string]$Size = '2560x1440', [string]$Out = '')
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
if (-not $Gltf) { $Gltf = "$g\frame-ir\out\world\crownjewel.gltf" }
if (-not $Out) { $Out = "$g\frame-ir\out\live\bench_offline.txt" }
if ($Variants.Count -eq 1) { $Variants = $Variants[0] -split ',(?=[A-Za-z0-9_-]+\|)' }
"[$(Get-Date -f HH:mm:ss)] $(Split-Path $Gltf -Leaf) $Size $(if ($Triple) { 'triple' } else { 'single' }), $Frames frames" | Add-Content $Out
$runLog = "$g\frame-ir\out\live\bench_offline_run.log"
for ($rep = 1; $rep -le $Repeat; $rep++) {
    foreach ($v in $Variants) {
        $name, $exe, $extra, $envs = $v -split '\|', 4
        if (-not $exe) { $exe = "$g\Godot_v4.7.2-stable_win64.exe" }
        $set = @(); if ($envs) { foreach ($e in $envs -split ';') { $k, $val = $e -split '=', 2; Set-Item "env:$k" $val; $set += $k } }
        $a = "--path `"$g\frame-ir\godot`" -s res://viewer/world_view.gd -- --gltf `"$Gltf`" --size $Size --lit --bench $Frames --out `"$g\frame-ir\out\live\bench.png`"" +
            $(if ($Triple) { ' --triple res://bench/g1/layout_auto.json' } else { '' }) + " $extra"
        Start-Process $exe -ArgumentList $a -RedirectStandardOutput $runLog -Wait
        $line = Select-String -Path $runLog -Pattern 'bench \d+ frames' | Select-Object -Last 1
        "$name (rep $rep): $(if ($line) { $line.Line -replace 'world_view: ', '' } else { 'no result (see ' + $runLog + ')' })" | Add-Content $Out
        foreach ($k in $set) { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
    }
}
"[$(Get-Date -f HH:mm:ss)] done" | Add-Content $Out
