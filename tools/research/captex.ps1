param([int]$Index = 10, [string]$Name = 'mugello', [string]$Ps = '955ae0b2', [int]$Slot = 7, [string]$Out = '', [string]$Pc = '', [switch]$All, [int]$MaxTex = 24)
# (2026-12-04) A texture as the running game holds it: one Free Play boot (tour.ps1's route, minimized, virtual pad
# only) to the grid of environment -Index, a frame capture, then the fetch slot -Slot of the first draw whose pixel
# shader hash starts with -Ps is read with the debug server's peek (the raw tiled bytes) into
# <Out>\tex-<name>.bin + tex-<name>.txt (the draw line: format, size, address, fetch words). Decode with
# python tools\research\captex_decode.py <Out>\tex-<name>.txt. Default: Mugello's road-line decals (ps 955ae0b2) and
# their lightmap atlas t7, whose right column (x 480-511) the file's atlas leaves black (LIVE.md "decals' light").
$ErrorActionPreference = 'Continue'
$r = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\FM3-ReGPU recomp')).Path
$sp = if ($Out) { $Out } else { (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\work')).Path }
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
Push-Location $r
. "$r\tools\tour.ps1" -Run "captex-$Name"
Pop-Location
if (-not (Start-TourBoot @{ REGPU_NO_PACKED_CONSTANTS = '1' })) { throw 'boot route failed' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { throw 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { throw 'pre-race menu not reached' }
Tour-Press A 11
Fm3 'env FM3_FREEZE_TIME 1' | Out-Null
Start-Sleep 3
Fm3 "shot $sp\tex-$Name.png" | Out-Null
$log = "$r\out\run\fm3.log"
$before = (Get-Content $log).Count
Fm3 'capture' | Out-Null
Fm3 'wait 3' | Out-Null
Start-Sleep 5
$lines = @(Get-Content $log | Select-Object -Skip $before)
$lines | Set-Content "$sp\tex-$Name.log"
# (-Pc "pc116 = 0.966797": the draws whose constants hold that text, e.g. one atlas rect; -All: every such draw's
# texture, one file per distinct address: tex-<name>-<k>.txt / .bin, k in draw order)
$found = New-Object System.Collections.Generic.List[string]; $hdr = $null; $seen = @{}
foreach ($l in $lines) {
    if ($l -match "draw #") {
        $hdr = if ($l -match "ps $Ps" -and $l -match " t$Slot=") { $l } else { $null }
        if ($hdr -and -not $Pc) { $found.Add($hdr); $hdr = $null }
    } elseif ($hdr -and $Pc -and $l.Contains($Pc)) { $found.Add($hdr); $hdr = $null }
    if ($found.Count -ge 1 -and -not $All) { break }
}
if ($found.Count -eq 0) { "no draw with ps $Ps and t$Slot in $($lines.Count) lines" }
$k = 0
foreach ($line in $found) {
    if (-not ($line -match " t$Slot=(\S+) (\d+)x(\d+)@([0-9A-F]{8})")) { continue }
    $fmt = $Matches[1]; $w = [int]$Matches[2]; $h = [int]$Matches[3]; $addr = [Convert]::ToUInt32($Matches[4], 16)
    if ($seen.ContainsKey($addr)) { continue }
    $seen[$addr] = 1
    $stem = if ($All) { Join-Path $sp "tex-$Name-$k" } else { Join-Path $sp "tex-$Name" }
    $k++
    Set-Content "$stem.txt" $line
    $bpp = switch -Regex ($fmt) { '^DXT1' { 4 } '^DXT[2-5]|^DXN' { 8 } '8888' { 32 } default { 32 } }
    $size = [int]([Math]::Max($w, 128) * [Math]::Max($h, 128) * $bpp / 8)
    $hex = New-Object System.Text.StringBuilder
    for ($o = 0; $o -lt $size; $o += 4096) {
        $n = [Math]::Min(4096, $size - $o); $got = $null
        # (a physical address through the mirrors: 0xA0000000 first, then 0xE0000000, 0xC0000000, 0x80000000)
        foreach ($base in 2684354560, 3758096384, 3221225472, 2147483648) {
            $res = (Fm3 ("peek {0:X8} {1}" -f ([uint64]$addr + $base + $o), $n)) | Out-String
            if ($res -match '"hex":"([0-9A-F]*)"') { $got = $Matches[1]; break }
        }
        if (-not $got) { $got = '00' * $n }
        [void]$hex.Append($got)
    }
    $bytes = [byte[]]::new($hex.Length / 2)
    for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($hex.ToString(2 * $i, 2), 16) }
    [IO.File]::WriteAllBytes("$stem.bin", $bytes)
    "read $fmt $w x $h at $('{0:X8}' -f $addr): $($bytes.Length) bytes -> $stem.bin"
    if ($k -ge $MaxTex) { break }
}
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
