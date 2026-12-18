# A / B variants of the live picture check (2026-11-30): live_compare.ps1 once per variant (one boot each; compare
# variants within this run, boots differ ~0.2), each variant's pictures kept as out\live\compare\ab-<name>-{grid,cam2,
# cam3}-{game,godot,cmp}.png, the compare lines in out\live\compare\ab.log. Run through tools\bg_run.ps1.
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\live\live_ab.ps1 -Variants "base:","hud:FM3_HUD=1;FM3_NAME_TAGS=0"
# A variant is name:ENV=value;ENV=value (env for the viewer and the game; "name:" = none). -Gltf: the scene
# (default out\world\crownjewel.gltf), -Cameras: as live_compare's (default 2: grid, chase, in-car).
param([string[]]$Variants = @('base:'), [string]$Gltf = '', [int]$Cameras = 2, [string]$Steps = '')  # (-Steps: as live_compare's, 2026-12-18)
$ErrorActionPreference = 'Continue'
$fi = (Resolve-Path "$PSScriptRoot\..\..").Path
if (-not $Gltf) { $Gltf = "$fi\out\world\crownjewel.gltf" }
$cmpd = "$fi\out\live\compare"
$log = "$cmpd\ab.log"
New-Item -ItemType Directory -Force $cmpd | Out-Null
# (one string from a -File call: split on commas between variants)
if ($Variants.Count -eq 1) { $Variants = $Variants[0] -split ',(?=[A-Za-z0-9_-]+:)' }
foreach ($v in $Variants) {
    $name, $envs = $v -split ':', 2
    $set = @()
    foreach ($e in ($envs -split ';')) { if ($e) { $k, $val = $e -split '=', 2; Set-Item "env:$k" $val; $set += $k } }
    "[$(Get-Date -f HH:mm:ss)] $name ($envs)" | Add-Content $log
    # (empty values are not passed: an empty -Gltf took the next switch as its value, 2026-12-18)
    $lcArgs = @('-Cameras', $Cameras)
    if ($Gltf) { $lcArgs += @('-Gltf', $Gltf) }
    if ($Steps) { $lcArgs += @('-Steps', $Steps) }
    & powershell -ExecutionPolicy Bypass -File "$fi\tools\live\live_compare.ps1" @lcArgs *>&1 |
        Select-String 'compare' | ForEach-Object { $_.Line } | Add-Content $log
    foreach ($k in @('grid', 'cam1', 'cam2', 'cam3', 'cam4', 'cam5') + @($Steps -split ',' | Where-Object { $_ } | ForEach-Object { ($_ -split ':')[0] })) { foreach ($s in 'game', 'godot', 'cmp') {
        if (Test-Path "$cmpd\$k-$s.png") { Copy-Item "$cmpd\$k-$s.png" "$cmpd\ab-$name-$k-$s.png" -Force } } }
    foreach ($k in $set) { Remove-Item "env:$k" -ErrorAction SilentlyContinue }
    Start-Sleep 5
}
"[$(Get-Date -f HH:mm:ss)] all done" | Add-Content $log
