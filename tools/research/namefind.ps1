# Where the game keeps each car's driver name (the HUD's red name tags; 2026-11-30): one hidden boot to the frozen
# grid with the live stream on (fm3.log names each car object) and FM3_LIVE_DUMP_CARS=1 (each car object's first
# 16 KB in the recomp's out\run), then the debug server's `find` for some AIPlayers last names and a 1 KB peek around
# each hit. Output: <Out>\find.txt, cars.txt, peek_<addr>.hex, the car dumps copied. Run through tools\bg_run.ps1.
param([string]$Out = "$PSScriptRoot\..\..\..\work\namefind", [string[]]$Names = @('Kato', 'Miller', 'Weber', 'Evans'))
$ErrorActionPreference = 'Continue'
$godot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$r = Join-Path (Split-Path -Parent $godot) 'FM3-ReGPU recomp'
New-Item -ItemType Directory -Force $Out | Out-Null
if ($Names.Count -eq 1) { $Names = $Names[0] -split ',' }
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
Get-ChildItem "$r\out\run\live_car_*.bin" -ErrorAction SilentlyContinue | Remove-Item
$log = "$r\out\run\fm3.log"; $t0 = Get-Date
$env:FM3_GRID_TEST = '1'; $env:FM3_MINIMIZED = '1'; $env:FM3_HUD = '0'; $env:FM3_LIVE = '1'; $env:FM3_LIVE_DUMP_CARS = '1'
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
while (((Get-Date) - $t0).TotalSeconds -lt 180) { Start-Sleep 3; if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $t0 -and ((Get-Content $log -Raw) -match 'grid test: frozen')) { break } }
foreach ($v in 'FM3_GRID_TEST', 'FM3_MINIMIZED', 'FM3_HUD', 'FM3_LIVE', 'FM3_LIVE_DUMP_CARS') { Set-Item "Env:$v" '' }
. "$r\tools\fm3ctl.ps1"
Start-Sleep 5
Select-String $log -Pattern 'live: car .* settings' | ForEach-Object { $_.Line } | Set-Content "$Out\cars.txt"
$found = @()
foreach ($n in $Names) {
    $res = Fm3 "find $n"
    "$n $res" | Add-Content "$Out\find.txt"
    foreach ($m in [regex]::Matches($res, '"address":"([0-9A-F]{8})"')) { $found += $m.Groups[1].Value }
}
foreach ($a in ($found | Select-Object -Unique | Select-Object -First 40)) {
    $start = [Convert]::ToUInt32($a, 16) - 256
    $hex = (Fm3 ("peek {0:X8} 1024" -f $start)) | Out-String
    if ($hex -match '"hex":"([0-9A-F]*)"') { $Matches[1] | Set-Content ("$Out\peek_{0:X8}.hex" -f $start) }
}
Copy-Item "$r\out\run\live_car_*.bin" $Out -ErrorAction SilentlyContinue
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
