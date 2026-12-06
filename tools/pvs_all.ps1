# pvs_all.ps1 (2026-12-06): every track scene's visibility cells (tools/fm3_pvs_cells.py -> out\world\<scene>_pvs.json),
# for the scenes built with the PVS sidecars (fm3_track_export.py: <scene>_pvsnodes.json / _pvsboxes.json). Needs
# out\world\ailines.json (tools/fm3_ailines.py) and the game's Media\Tracks (the second disc's folder has every track).
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\pvs_all.ps1 [-MediaRoot <...\Media\Tracks>]
param([string]$MediaRoot = '')
$repo = Split-Path -Parent $PSScriptRoot
if (-not $MediaRoot) { $MediaRoot = Join-Path $repo '..\..\FM3-files\game\Media\Tracks' }
$world = Join-Path $repo 'out\world'
$tracks = @{}
Get-ChildItem $MediaRoot -Directory | ForEach-Object { $tracks[$_.Name.ToLower()] = $_.FullName }
foreach ($n in (Get-ChildItem $world -Filter '*_pvsnodes.json')) {
    $scene = $n.FullName -replace '_pvsnodes\.json$', '.gltf'
    $name = [IO.Path]::GetFileNameWithoutExtension($scene)
    $t = $tracks[$name]
    if (-not $t) { Write-Host "${name}: no track folder (a test scene?), left out"; continue }
    Write-Host "== $name"
    python (Join-Path $repo 'tools\fm3_pvs_cells.py') $scene $t (Join-Path $world 'ailines.json')
}
