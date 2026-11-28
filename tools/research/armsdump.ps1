# The first-person driver's arms as the game draws them in the in-car view (2026-11-28): one boot to the frozen grid
# with REGPU_TRACE_VC=1, the in-car camera, a capture, then the arms' vertex buffer, index lists and the gloves' logo
# texture read with peek. Output in Godot\work\arms_dump (game data, outside the repo): cap.txt (the capture's log),
# vb.hex, ib_<draw>.hex, logo.hex + logo.txt, view.png. Then: python tools\fm3_driver_fp.py ..\work\arms_dump
# out\cars\hon_crxsi_91_anchors.json out\cars\driver_fp (LIVE.md "The first-person arms").
# (Fixed 2026-11-28 ~17:00: in the capture log a draw's "indices (initiator ...)" line comes just BEFORE its "draw #n"
# line; the first version took the one after it, so every arm mesh got the next draw's list: the logo's list stood
# for the grey draw, the glove's for the dark one, and the dark sleeves' own list was never read.)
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
# (the first press is dropped, the second reaches the in-car view)
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
Fm3 'press RB 500' | Out-Null; Start-Sleep 3
Fm3 "shot $out\view.png" | Out-Null
$before = (Get-Content $log).Count
Fm3 "capture" | Out-Null
Fm3 "wait 3" | Out-Null
Start-Sleep 3
$lines = @(Get-Content $log | Select-Object -Skip $before)
$lines | Set-Content "$out\cap.txt"
# (a physical address through the mirrors: 0xA0000000 first; a page reported "not mapped" there is tried at 0xE0000000,
# 0xC0000000 and 0x80000000)
function Read-Mem([uint32]$addr, [int]$size, [string]$file) {
    $hex = New-Object System.Text.StringBuilder
    for ($o = 0; $o -lt $size; $o += 1024) {
        $n = [Math]::Min(1024, $size - $o)
        $got = $null
        foreach ($base in 2684354560, 3758096384, 3221225472, 2147483648) {
            $res = (Fm3 ("peek {0:X8} {1}" -f ([uint64]$addr + $base + $o), $n)) | Out-String
            if ($res -match '"hex":"([0-9A-F]*)"') { $got = $Matches[1]; break }
        }
        if (-not $got) { "  $('{0:X8}' -f ($addr + $o)): unreadable in every mirror"; $got = '' }
        [void]$hex.Append($got)
    }
    Set-Content $file $hex.ToString() -NoNewline
    "$file : $($hex.Length / 2) of $size bytes"
}
$vbDone = $false
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -notmatch 'draw #(\d+) vs (56916c22af0dc846|52849793850ea0d3|0fe492477011ede7|11a5ef0a6d894766)') { continue }
    $d = $Matches[1]; $vs = $Matches[2]
    # (its index list: the "indices" line just before the draw line)
    if ($i -gt 0 -and $lines[$i - 1] -match 'indices \(initiator ([0-9A-F]{8}) dma ([0-9A-F]{8})') {
        $ini = [Convert]::ToUInt32($Matches[1], 16); $n = $ini -shr 16; $bytes = if ($ini -band 0x800) { 4 } else { 2 }
        "draw $d initiator $($Matches[1]) : $n indices x $bytes bytes"
        Read-Mem ([Convert]::ToUInt32($Matches[2], 16)) ($n * $bytes) "$out\ib_$d.hex"
    } else { "draw $d : no index line before it" }
    if ($vs -eq '0fe492477011ede7' -and $lines[$i] -match 't1=(\S+) (\d+)x(\d+)@([0-9A-F]{8})') {
        # (the gloves' logo: this draw writes its fetch slot 1 straight out, alpha-blended)
        Set-Content "$out\logo.txt" $lines[$i]
        Read-Mem ([Convert]::ToUInt32($Matches[4], 16)) ([int]$Matches[2] * [int]$Matches[3] * 4) "$out\logo.hex"
    }
    for ($j = $i + 1; $j -lt [Math]::Min($i + 400, $lines.Count) -and -not $vbDone; $j++) {
        if ($lines[$j] -match 'draw #\d+ vs') { break }
        if ($lines[$j] -match 'vf95: ([0-9A-F]{8}) size (\d+)') {
            Read-Mem ([Convert]::ToUInt32($Matches[1], 16)) ([int]$Matches[2]) "$out\vb.hex"; $vbDone = $true
        }
    }
}
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
