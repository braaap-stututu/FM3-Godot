# Disk space without deleting anything (2026-12-19, HANDOFF.md "Disk space"): packs the test screenshots (png_repack.py,
# pixels unchanged) and compresses the built models with Windows' own LZX (compact.exe: programs read them as before).
# Run it after a batch of live tests or after building cars / tracks (a rewritten file is uncompressed again):
#     & .\frame-ir\tools\bg_run.ps1 -Cmd 'powershell -ExecutionPolicy Bypass -File "<abs>\frame-ir\tools\shrink.ps1"' -Log <file>
param([switch]$ModelsOnly, [switch]$ScreenshotsOnly)
$ir = Split-Path $PSScriptRoot -Parent
$godot = Split-Path $ir -Parent
$fm3 = Join-Path (Split-Path $godot -Parent) 'FM3-ReGPU recomp\out'
$drive = Get-PSDrive ($ir.Substring(0, 1))
'{0:N1} GB free' -f ($drive.Free / 1GB)
if (-not $ModelsOnly) {
    $dirs = @("$ir\out\live", "$godot\work") + ('run', 'perf', 'run-issues', 'shots' | ForEach-Object { "$fm3\$_" }) | Where-Object { Test-Path $_ }
    & python "$PSScriptRoot\png_repack.py" @dirs --workers 5
}
if (-not $ScreenshotsOnly) {
    foreach ($d in 'cars', 'world', 'imports') {
        if (Test-Path "$ir\out\$d") { & compact.exe /c /i "/s:$ir\out\$d" /exe:lzx *.bin *.gltf *.json *.bct | Select-Object -Last 3 }
    }
}
'{0:N1} GB free' -f ((Get-PSDrive $drive.Name).Free / 1GB)
