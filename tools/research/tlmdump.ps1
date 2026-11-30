# The cars' track lightmap (2026-11-30): the cockpit / paint shaders' fetch 10 (trackLightmapSampler, 8888 256 x 256),
# projected onto the cars from above through vc11-13. One hidden boot to the frozen grid with REGPU_TRACE_VC=1, a
# capture, then the texture read from memory (peek through the physical mirrors) into <Out>\tlm.bin plus the capture
# log <Out>\cap.txt; tools\research\tlmdecode.py decodes it. Run through tools\bg_run.ps1.
param([string]$Out = "$PSScriptRoot\..\..\..\work\tlm_dump")
$ErrorActionPreference = 'Continue'
$godot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$r = Join-Path (Split-Path -Parent $godot) 'FM3-ReGPU recomp'
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$log = "$r\out\run\fm3.log"; $t0 = Get-Date
$env:FM3_GRID_TEST = '1'; $env:FM3_MINIMIZED = '1'; $env:FM3_HUD = '0'; $env:REGPU_TRACE_VC = '1'
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
while (((Get-Date) - $t0).TotalSeconds -lt 180) { Start-Sleep 3; if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $t0 -and ((Get-Content $log -Raw) -match 'grid test: frozen')) { break } }
foreach ($v in 'FM3_GRID_TEST', 'FM3_MINIMIZED', 'FM3_HUD', 'REGPU_TRACE_VC') { Set-Item "Env:$v" '' }
. "$r\tools\fm3ctl.ps1"
Start-Sleep 5
$before = (Get-Content $log).Count
Fm3 'capture' | Out-Null
Fm3 'wait 3' | Out-Null
Start-Sleep 5
$lines = @(Get-Content $log | Select-Object -Skip $before)
$lines | Set-Content "$Out\cap.txt"
$m = $lines | Select-String 't10=8888 256x256@([0-9A-F]{8})' | Select-Object -First 1
if ($m) {
    $addr = [Convert]::ToUInt32($m.Matches[0].Groups[1].Value, 16)
    "t10 at $('{0:X8}' -f $addr)" | Set-Content "$Out\info.txt"
    $hex = New-Object System.Text.StringBuilder
    for ($o = 0; $o -lt 262144; $o += 1024) {
        $got = $null
        foreach ($base in 2684354560, 3758096384, 3221225472, 2147483648) {
            $res = (Fm3 ("peek {0:X8} 1024" -f ([uint64]$addr + $base + $o))) | Out-String
            if ($res -match '"hex":"([0-9A-F]*)"') { $got = $Matches[1]; break }
        }
        if (-not $got) { $got = '00' * 1024 }
        [void]$hex.Append($got)
    }
    $hex.ToString() | Set-Content "$Out\tlm.hex"
} else { 'no t10 8888 256x256 fetch in the capture' | Set-Content "$Out\info.txt" }
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
