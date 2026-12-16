# import_finish.ps1: the common steps after an import's export (IMPORTING.md), hidden and at low priority.
#
#   & .\tools\import_finish.ps1 -Gltf out\imports\world\<scene>.gltf -From <FM3 scene> [-EnvArgs '--no-sky --sun 9.4,-136.5']
#       [-NoAo] [-Views 'name:x,y,z:x,y,z;name2:...'] [-Size 1600x900]
#
# 1. tools/import_env.py <gltf> --from <donor> <EnvArgs>   (FM3 sky, sun, TrackSettings, foliage marks)
# 2. tools/import_ao.py <gltf>                              (sky-occlusion bake; skipped with -NoAo)
# 3. one picture per view (world_view.gd --lit) into out\imports\world\<scene>_look_<name>.png
# Everything that starts Godot runs through bg_run.ps1 (the invisible desktop; never on the user's).
param(
    [Parameter(Mandatory = $true)][string]$Gltf,
    [Parameter(Mandatory = $true)][string]$From,
    [string]$EnvArgs = '',
    [switch]$NoAo,
    [string]$Views = '',
    [string]$Size = '1600x900'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot  # frame-ir
$gl = (Resolve-Path (Join-Path $root $Gltf) -ErrorAction SilentlyContinue)
if (-not $gl) { $gl = Resolve-Path $Gltf }
$gl = $gl.Path
$scene = [IO.Path]::GetFileNameWithoutExtension($gl)
$work = Join-Path $root "work\finish"
New-Item -ItemType Directory -Force $work | Out-Null
$bg = Join-Path $PSScriptRoot 'bg_run.ps1'
$godot = Join-Path (Split-Path -Parent $root) 'Godot_v4.7.2-stable_win64.exe'

Write-Host "1. import_env ($From $EnvArgs)"
& python (Join-Path $PSScriptRoot 'import_env.py') $gl --from $From @($EnvArgs -split ' ' | Where-Object { $_ })
if ($LASTEXITCODE) { throw "import_env failed" }

if (-not $NoAo) {
    Write-Host "2. import_ao (hidden)"
    $log = Join-Path $work "$scene`_ao.log"
    & $bg -Cmd "python `"$(Join-Path $PSScriptRoot 'import_ao.py')`" `"$gl`"" -Log $log -Priority belownormal
    Get-Content $log -Tail 2
}

if ($Views) {
    Write-Host "3. pictures"
    $lines = @()
    $outs = @()
    foreach ($v in $Views -split ';') {
        $p = $v -split ':'
        if ($p.Count -ne 3) { throw "a view is name:x,y,z:x,y,z ($v)" }
        $out = Join-Path (Split-Path -Parent $gl) "$scene`_look_$($p[0]).png"
        $outs += $out
        $lines += "`"$godot`" --path `"$(Join-Path $root 'godot')`" -s res://viewer/world_view.gd -- --gltf `"$gl`" --out `"$out`" --size $Size --lit --look-from $($p[1]) --look-at $($p[2])"
    }
    $cmd = Join-Path $work "$scene`_views.cmd"
    Set-Content -Path $cmd -Value $lines -Encoding ascii
    $log = Join-Path $work "$scene`_views.log"
    & $bg -Cmd "cmd /c `"$cmd`"" -Log $log -Priority belownormal
    Select-String -Path $log -Pattern 'world_view: (saved|exposure:)|ERROR' | ForEach-Object { $_.Line }
}
