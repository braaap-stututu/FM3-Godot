# The Free Play manufacturer screen (2026-12-01): boots to it through the tour route and saves a screenshot after each of
# -Steps presses right (and down: -Down), to find a manufacturer's place (e.g. Honda for the CR-X's steering poses).
# Run through tools\bg_run.ps1. Output: <Out>\manu_<k>.png
param([int]$Steps = 20, [string]$Button = 'RIGHT', [string]$Out = "$PSScriptRoot\..\..\..\work\manuprobe", [int]$Manu = -1)
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
Push-Location $r
. "$r\tools\tour.ps1" -Run "manuprobe"
Pop-Location
$env:FM3_MINIMIZED = '1'
Start-Process cmd.exe "/c `"$r\play.cmd`"" -WindowStyle Hidden
Remove-Item env:FM3_MINIMIZED
Start-Sleep 20
Tour-Conn
if (-not (Tour-Expect mainmenu { Fm3 'press A 400' | Out-Null; Start-Sleep 5 } 8 'title')) { throw 'no main menu' }
Tour-Press DOWN 1; Tour-Press A 4                # Free Play (Quick Race highlighted)
Tour-Press A 5                                   # Quick Race: the manufacturer screen
# (-Manu N: N steps right on the manufacturer screen, A, then the shots along its car list: car_<k>.png)
$tag = 'manu'
if ($Manu -ge 0) {
    for ($i = 0; $i -lt $Manu; $i++) { Tour-Press RIGHT 1.0 }
    Tour-Press A 5
    $tag = 'car'
}
for ($k = 0; $k -le $Steps; $k++) {
    if ($k -gt 0) { Tour-Press $Button 1.2 }
    Fm3 "shot $Out\$($tag)_$k.png" | Out-Null
    Start-Sleep 1
}
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
