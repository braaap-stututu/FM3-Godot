# FM3 menu steps for the EVO car test. -Boot: boot to Free Play's manufacturer list. -Keys "RIGHT*3,A": presses, then a shot.
param([switch]$Each, [switch]$Boot, [string]$Keys = '', [string]$Shot = 'step', [double]$Gap = 1.2)
$ErrorActionPreference = 'Continue'
Push-Location 'G:\claude code projects\FM3-ReGPU recomp'
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
. .\tools\tour.ps1 -Run evocar
if ($Boot) {
    if (Get-Process fm3 -ErrorAction SilentlyContinue) { 'fm3 running'; Pop-Location; exit 1 }
    $env:FM3_MINIMIZED = '1'; $env:FM3_MOD_PFP3 = 'off'
    Start-Process cmd.exe "/c `"$TourRoot\play.cmd`"" -WindowStyle Hidden
    Remove-Item env:FM3_MINIMIZED; Remove-Item env:FM3_MOD_PFP3
    Start-Sleep 20; Tour-Conn
    if (-not (Tour-Expect mainmenu { Fm3 'press A 400' | Out-Null; Start-Sleep 5 } 8 'title')) { 'no main menu'; Pop-Location; exit 2 }
    Tour-Press DOWN 1; Tour-Press A 4; Tour-Press A 5
}
foreach ($k in ($Keys -split ',' | Where-Object { $_ })) {
    $n = 1; $b = $k; if ($k -match '^(\w+)\*(\d+)$') { $b = $matches[1]; $n = [int]$matches[2] }
    for ($i = 0; $i -lt $n; $i++) { Fm3 "hold $b" | Out-Null; Start-Sleep -Milliseconds 120; Fm3 "release $b" | Out-Null; Start-Sleep -Milliseconds ([int]($Gap*1000)); if ($Each) { Tour-Shot ("{0}-{1}-{2:D2}" -f $Shot, $b, $i) | Out-Null } }
}
Start-Sleep 1
Tour-Shot $Shot
Pop-Location
