# crowd3d_layouts.ps1: every layout's 3D crowd for the track scenes that hold several layouts (2026-12-04 night, layouts
# as overlays): <scene>_L<NN>_crowd.json from Ribbon_NN's .crowd (tools/fm3_crowd3d.py); the viewer loads the shown
# layout's. Scenes from <scene>_layouts.json in out\world.
#
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\crowd3d_layouts.ps1 [-Fm3 <FM3-ReGPU recomp>] [-Disc2 <...\Media\Tracks>]
param([string]$Fm3 = '', [string]$Disc2 = '')
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (-not $Fm3) { $Fm3 = Join-Path (Split-Path -Parent (Split-Path -Parent $repo)) 'FM3-ReGPU recomp' }
if (-not $Disc2) { $Disc2 = Join-Path (Split-Path -Parent (Split-Path -Parent $repo)) 'FM3-files\game\Media\Tracks' }
$disc1 = Join-Path $Fm3 'reference\rexglue recomp reference\hl360-forza3\game\disc1\Media\Tracks'
$py = if (Get-Command python -ErrorAction SilentlyContinue) { 'python' } else { 'py' }
foreach ($lj in Get-ChildItem (Join-Path $repo 'out\world') -Filter '*_layouts.json') {
    $scene = $lj.Name -replace '_layouts\.json$', ''
    $media = @($disc1, $Disc2) | ForEach-Object { Get-ChildItem $_ -Directory -ErrorAction SilentlyContinue } |
        Where-Object { $_.Name.ToLower() -eq $scene } | Select-Object -First 1
    if (-not $media) { Write-Host "${scene}: no track folder"; continue }
    foreach ($n in (Get-Content $lj.FullName -Raw | ConvertFrom-Json).layouts) {
        $crowd = Get-ChildItem (Join-Path $media.FullName ('Ribbon_{0:D2}' -f [int]$n)) -Filter *.crowd -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $crowd) { continue }
        $out = Join-Path $lj.DirectoryName ('{0}_L{1:D2}_crowd.json' -f $scene, [int]$n)
        & $py (Join-Path $repo 'tools\fm3_crowd3d.py') $crowd.FullName $out
    }
}
