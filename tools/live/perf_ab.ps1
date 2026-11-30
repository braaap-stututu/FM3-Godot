# Renderer settings A/B (2026-11-30; RENDERER-OPTIMIZATION.md): live_smooth.ps1 once per variant, each with a temporary
# godot\override.cfg (Godot reads it at start; removed after each run), the fps lines collected in
# out\live\smooth\perf_ab.log. Run through tools\bg_run.ps1. A variant is name|<override.cfg lines separated by ';'>[|ENV=v;ENV2=v]
# (the viewer's environment for that variant, e.g. "nolayers||FM3_SUN_LAYERS=0").
#   perf_ab.ps1 -Variants "base|","noprepass|[rendering];driver/depth_prepass/enable=false" [-Cameras 2] [-Seconds 30]
param([string[]]$Variants = @('base|'), [int]$Cameras = 0, [int]$Seconds = 30, [string]$Gltf = '')
$ErrorActionPreference = 'Continue'
$fi = (Resolve-Path "$PSScriptRoot\..\..").Path
if (-not $Gltf) { $Gltf = "$fi\out\world\crownjewel.gltf" }
if ($Variants.Count -eq 1) { $Variants = $Variants[0] -split ',(?=[A-Za-z0-9_-]+\|)' }
$ov = "$fi\godot\override.cfg"
$log = "$fi\out\live\smooth\perf_ab.log"
New-Item -ItemType Directory -Force "$fi\out\live\smooth" | Out-Null
if (Test-Path $ov) { throw "$ov exists: not touching it" }
foreach ($v in $Variants) {
    $name, $lines, $envs = $v -split '\|', 3
    $set = @(); if ($envs) { foreach ($e in $envs -split ';') { $k, $val = $e -split '=', 2; Set-Item "env:$k" $val; $set += $k } }
    if ($lines) { ($lines -split ';') -join "`n" | Out-File -Encoding ascii $ov }
    "[$(Get-Date -f HH:mm:ss)] $name ($lines) ($envs) cameras $Cameras" | Add-Content $log
    & powershell -ExecutionPolicy Bypass -File "$fi\tools\live\live_smooth.ps1" -Seconds $Seconds -Gltf $Gltf -Cameras $Cameras -Tag "perf_$name" *>&1 |
        Select-String 'viewer \d+ fps|frames at' | Select-Object -First 4 | ForEach-Object { $_.Line } | Add-Content $log
    if (Test-Path $ov) { Remove-Item $ov }
    foreach ($k in $set) { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
    Start-Sleep 5
}
"[$(Get-Date -f HH:mm:ss)] all done" | Add-Content $log
