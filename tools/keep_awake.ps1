# keep_awake.ps1 -Until '2026-12-21 00:00' [-Display]: holds the PC from idle sleep until that time, without touching any power
# setting (SetThreadExecutionState; gone when this process ends). -Display: the monitors too (a sleeping DisplayPort monitor
# makes every Vulkan program fail at start). Started hidden and detached (2026-12-12, the user: "keep this pc from resting"):
#   . .\quiet_start.ps1; Start-Quiet -FilePath powershell.exe -ArgumentList '-File ...\keep_awake.ps1 -Until "..."' -Idle -Desktop fm3bg
# Check: powercfg /requests (as administrator). Stop: end the powershell process whose command line has keep_awake.ps1.
param([Parameter(Mandatory = $true)][datetime]$Until, [switch]$Display)
Add-Type -Namespace Win32 -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);'
$flags = [uint32]2147483649  # ES_CONTINUOUS | ES_SYSTEM_REQUIRED
if ($Display) { $flags = $flags -bor 2 }
while ((Get-Date) -lt $Until) {
    if ([Win32.Power]::SetThreadExecutionState($flags) -eq 0) { 'failed'; exit 1 }
    Start-Sleep 60
}
[void][Win32.Power]::SetThreadExecutionState([uint32]2147483648)
