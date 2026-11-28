# The first-person driver's arms as the game draws them in the in-car view (2026-11-28): one boot to the frozen grid
# with REGPU_TRACE_VC=1, the in-car camera, a capture, then the arms' vertex buffer and index lists read with peek.
# Output in Godot\work\arms_dump (game data, outside the repo): cap.txt (the capture's log), vb.hex, ib_<draw>.hex,
# view.png. Then: python tools\fm3_driver_fp.py ..\work\arms_dump out\cars\hon_crxsi_91_anchors.json out\cars\driver_fp
# (LIVE.md "The first-person arms").
$ErrorActionPreference = 'Continue'
$godot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$r = Join-Path (Split-Path -Parent $godot) 'FM3-ReGPU recomp'
$out = Join-Path $godot 'work\arms_dump'
New-Item -ItemType Directory -Force $out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$log = "$r\out\run\fm3.log"; $t0 = Get-Date
$env:FM3_GRID_TEST = '1'; $env:FM3_MINIMIZED = '1'; $env:FM3_HUD = '0'; $env:REGPU_TRACE_VC = '1'
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
while (((Get-Date) - $t0).TotalSeconds -lt 180) { Start-Sleep 3; if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $t0 -and ((Get-Content $log -Raw) -match 'grid test: frozen')) { break } }
foreach ($v in 'FM3_GRID_TEST', 'FM3_MINIMIZED', 'FM3_HUD', 'REGPU_TRACE_VC') { Set-Item "Env:$v" '' }
. "$r\tools\fm3ctl.ps1"
Start-Sleep 5
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
Fm3 "shot $out\view.png" | Out-Null
$before = (Get-Content $log).Count
Fm3 "capture" | Out-Null
Fm3 "wait 3" | Out-Null
Start-Sleep 3
$lines = @(Get-Content $log | Select-Object -Skip $before)
$lines | Set-Content "$out\cap.txt"
function Read-Mem([uint32]$addr, [int]$size, [string]$file) {
    $hex = New-Object System.Text.StringBuilder
    for ($o = 0; $o -lt $size; $o += 1024) {
        $n = [Math]::Min(1024, $size - $o)
        $res = Fm3 ("peek {0:X8} {1}" -f ([uint64]$addr + 2684354560 + $o), $n)
        [void]$hex.Append((($res | Out-String) -replace '(?s).*"hex":"([0-9A-F]*)".*', '$1'))
    }
    Set-Content $file $hex.ToString() -NoNewline
    "$file : $($hex.Length / 2) of $size bytes"
}
$vbDone = $false
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match 'draw #(\d+) vs (56916c22af0dc846|52849793850ea0d3|0fe492477011ede7|11a5ef0a6d894766)') {
        $d = $Matches[1]
        for ($j = $i + 1; $j -lt [Math]::Min($i + 400, $lines.Count); $j++) {
            if ($lines[$j] -match 'draw #\d+ vs') { break }
            if (-not $vbDone -and $lines[$j] -match 'vf95: ([0-9A-F]{8}) size (\d+)') {
                Read-Mem ([Convert]::ToUInt32($Matches[1], 16)) ([int]$Matches[2]) "$out\vb.hex"; $vbDone = $true
            }
            if ($lines[$j] -match 'indices \(initiator ([0-9A-F]{8}) dma ([0-9A-F]{8})') {
                $ini = [Convert]::ToUInt32($Matches[1], 16); $n = $ini -shr 16; $bytes = if ($ini -band 0x800) { 4 } else { 2 }
                "draw $d initiator $($Matches[1]) : $n indices x $bytes bytes"
                Read-Mem ([Convert]::ToUInt32($Matches[2], 16)) ($n * $bytes) "$out\ib_$d.hex"
            }
        }
    }
}
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
