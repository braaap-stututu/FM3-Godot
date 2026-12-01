# Every track's other layouts as their own scenes (2026-12-01; not run yet: ~34 scenes, ~22 GB beside the 14 GB of the
# 21 base scenes, ~45 min at idle). The live viewer already starts on out\world\<track>_<NN>.gltf when the race's layout
# NN has one (world_view.gd _live_track), else on <track>.gltf (built from the track's first .pvs; CrownJewel's 04).
# Only the Ribbon_NN folders with their own .pvs (the others: the base scene). Run through tools\bg_run.ps1:
#   powershell -ExecutionPolicy Bypass -File frame-ir\tools\build_layouts.ps1 [-Tracks CrownJewel,Motegi] [-Log <file>]
param([string]$Tracks = '', [string]$Log = '')
$ErrorActionPreference = 'Continue'
$fi = (Resolve-Path "$PSScriptRoot\..").Path
$root = (Resolve-Path "$fi\..\..").Path
$disc1 = "$root\FM3-ReGPU recomp\reference\rexglue recomp reference\hl360-forza3\game\disc1\Media\Tracks"
$disc2 = "$root\FM3-files\game\Media\Tracks"
if (-not $Log) { $Log = "$fi\out\world\build_layouts.log" }
$base = @{ 'CrownJewel' = '04' }   # (the base scene's layout where build_all uses -Ribbon)
$want = if ($Tracks) { $Tracks -split ',' } else { @() }
Set-Location $fi
"[$(Get-Date -f HH:mm:ss)] start" | Add-Content $Log
foreach ($media in $disc1, $disc2) {
    foreach ($t in (Get-ChildItem $media -Directory | Where-Object { $_.Name -notlike 'UI*' -and $_.Name -notin 'PhysicsTrack', 'TestTrackinfield' })) {
        if ($want.Count -and $want -notcontains $t.Name) { continue }
        $pvsList = @(Get-ChildItem $t.FullName -Recurse -Filter *.pvs | Sort-Object FullName)
        if ($pvsList.Count -lt 2) { continue }
        $first = if ($base.ContainsKey($t.Name)) { $base[$t.Name] } else { $pvsList[0].Directory.Name.Substring(7) }
        foreach ($p in $pvsList) {
            $nn = $p.Directory.Name.Substring(7)
            if ($nn -eq $first) { continue }
            $out = "$($t.Name.ToLower())_$nn"
            "[$(Get-Date -f HH:mm:ss)] $($t.Name) $nn -> $out" | Add-Content $Log
            $mr = if ($media -eq $disc2) { @('-MediaRoot', $disc2) } else { @() }
            & powershell -ExecutionPolicy Bypass -File "$fi\tools\build_track.ps1" -Track $t.Name -Ribbon $nn -OutName $out @mr *>&1 | Select-String 'model files|Traceback|Error' | Add-Content $Log
            $crowd = Get-ChildItem $p.Directory.FullName -Filter *.crowd | Select-Object -First 1
            if ($crowd) { & python tools\fm3_crowd3d.py $crowd.FullName "out\world\$out.gltf" *>&1 | Select-Object -Last 1 | Add-Content $Log }
        }
    }
}
"[$(Get-Date -f HH:mm:ss)] all done" | Add-Content $Log
