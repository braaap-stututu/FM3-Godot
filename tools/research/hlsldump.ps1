# ReGPU's HLSL of some shaders as the game uses them on the frozen grid (2026-11-30): one boot (FM3_GRID_TEST, the
# in-car view with -InCar), then the debug server's `hlsl <hash> <path>` for each; files in the recomp's out\run\out\hlsl.
# Run through tools\bg_run.ps1 (hidden desktop).
#   hlsldump.ps1 -Hashes 09716012e9f6b3e1,1074f157fdbf9db8 [-InCar]
param([string[]]$Hashes, [switch]$InCar)
$ErrorActionPreference = 'Continue'
$godot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$r = Join-Path (Split-Path -Parent $godot) 'FM3-ReGPU recomp'
if ($Hashes.Count -eq 1) { $Hashes = $Hashes[0] -split ',' }
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$log = "$r\out\run\fm3.log"; $t0 = Get-Date
$env:FM3_GRID_TEST = '1'; $env:FM3_MINIMIZED = '1'; $env:FM3_HUD = '0'
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
while (((Get-Date) - $t0).TotalSeconds -lt 180) { Start-Sleep 3; if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $t0 -and ((Get-Content $log -Raw) -match 'grid test: frozen')) { break } }
foreach ($v in 'FM3_GRID_TEST', 'FM3_MINIMIZED', 'FM3_HUD') { Set-Item "Env:$v" '' }
. "$r\tools\fm3ctl.ps1"
Start-Sleep 5
if ($InCar) { Fm3 'press RB 500' | Out-Null; Start-Sleep 3; Fm3 'press RB 500' | Out-Null; Start-Sleep 3 }
New-Item -ItemType Directory -Force "$r\out\run\out\hlsl" | Out-Null
foreach ($h in $Hashes) { "hlsl $h -> $(Fm3 "hlsl $h out/hlsl/sh_$h.hlsl")"; Start-Sleep 1 }
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
