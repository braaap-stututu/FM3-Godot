# The game's exposure over time while the AI drives the player's car (2026-12-12): boots FM3 to Free Play environment -Index,
# starts the race, then edits the final pass (ps 5b7efac9b0c87a00) to show the scene / 4 with (0.1 - B) / (W - B) x 4 in the
# bottom-right corner (display gamma off) and takes -Shots shots, -Every s apart, from -Start s after the race began; -CamEvery n: the next camera after every n shots.
# lumdrive.py reads them: the scene's mean, the W and L each shows, and L simulated from the means by ToneMapeDelay.
param([int]$Index = 24, [string]$Name = 'motegi', [string]$Out = "$env:TEMP\lumdrive", [double]$Start = 20, [int]$Shots = 40, [double]$Every = 0.5, [int]$Cams = 0, [int]$CamEvery = 0, [int]$FreshAt = -1)
$ErrorActionPreference = 'Continue'
$g = (Resolve-Path "$PSScriptRoot\..\..\..").Path
$r = (Resolve-Path "$g\..\FM3-ReGPU recomp").Path
New-Item -ItemType Directory -Force $Out | Out-Null
if (Get-Process fm3 -ErrorAction SilentlyContinue) { throw 'fm3 is running' }
$env:Path = "$env:LOCALAPPDATA\Programs\Python\Python312;$env:Path"
$env:FM3_UPSCALER = 'off'; $env:FM3_MSAA = '4'; $env:FM3_AA = 'off'; $env:FM3_AI_PLAYER = '1'
Push-Location $r
. "$r\tools\tour.ps1" -Run "lum-$Name"
Pop-Location
if (-not (Start-TourBoot @{ })) { throw 'boot route failed' }
for ($i = 0; $i -lt $Index; $i++) { Tour-Press RIGHT 0.9 }
if (-not (Tour-Expect trackselect { Tour-Press A 4 } 2 "$Index-trackselect")) { throw 'track select not reached' }
Tour-Press A 2
Start-Sleep 70
if (-not (Tour-Expect menu { Tour-Press LB 1 } 3 "$Index-prerace")) { throw 'pre-race menu not reached' }
Tour-Press A $Start
for ($k = 0; $k -lt $Cams; $k++) { Fm3 'press RB 500' | Out-Null; Start-Sleep 2 }
Fm3 'switch REGPU_NO_GAMMA 1' | Out-Null
$t = 'TFetch2D(0, float3(input.o[0].x, input.o[0].y, input.o[0].x), false, 0.0, float2(0.0, 0.0)).xyz * 0.25'
Fm3 "ps 5b7efac9b0c87a00 (input.o[0].x < 0.04 && input.o[0].y < 0.07) ? float4(input.o[1].yyy * 4.0, 1) : float4($t, 1)" | Out-Null
Start-Sleep 4
$w = [Diagnostics.Stopwatch]::StartNew()
Remove-Item "$Out\$Name-l*.png" -ErrorAction SilentlyContinue
for ($i = 0; $i -lt $Shots; $i++) {
    if ($CamEvery -gt 0 -and $i -gt 0 -and $i % $CamEvery -eq 0) { Fm3 'press RB 500' | Out-Null; "camera"; Start-Sleep 1 }
    if ($i -eq $FreshAt) { # (L set to the scene's fresh mean for a second, then the game's own pass again)
        Fm3 'ps 4a17014edfabf5f0 float4((r0.x + r0.y).xxx, 1)' | Out-Null; Start-Sleep 2; Fm3 'ps 4a17014edfabf5f0' | Out-Null; 'fresh'; Start-Sleep 1
    }
    "shot $i $([math]::Round($w.Elapsed.TotalSeconds, 2))"
    Fm3 "shot $Out\$Name-l$i.png" | Out-Null
    Start-Sleep -Milliseconds ([int]($Every * 1000))
}
Fm3 'ps 5b7efac9b0c87a00' | Out-Null
Get-Process fm3 -ErrorAction SilentlyContinue | % { $_.CloseMainWindow() | Out-Null }
Start-Sleep 8
Get-Process fm3 -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
