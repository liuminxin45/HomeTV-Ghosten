# Read-only shortcut for the paired household. Arguments override each default.
# No adb connect, app launch, input injection, automatic file copy or console log.
$ErrorActionPreference = 'Stop'
$python = Join-Path $env:LOCALAPPDATA 'GhostenTV\agent-venv\Scripts\python.exe'
if (!(Test-Path -LiteralPath $python -PathType Leaf)) {
    $python = (Get-Command python.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
}
$reader = Join-Path $PSScriptRoot 'trial_report.py'
# Use the lab's paired target instead of a second, stale DHCP address.
$deviceArgs = @()
if ($args -notcontains '--device' -and -not ($args -like '--device=*')) {
    $device = $env:GHOSTEN_TV
    if (!$device -and (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue)) {
        $task = Get-ScheduledTask -TaskName 'Ghosten TV - Isolated Lab' -ErrorAction SilentlyContinue
        $prefix = '-B "' + (Join-Path $PSScriptRoot 'tv_lab.py') + '" tick --device '
        if ($task.Actions.Count -eq 1 -and $task.Actions[0].Arguments.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            $device = $task.Actions[0].Arguments.Substring($prefix.Length)
        }
    }
    if ($device -match '^[a-zA-Z0-9_.:-]+$') { $deviceArgs = @('--device', $device) }
}
& $python -B -X utf8 $reader @deviceArgs --nas '\\nas\GhostenMedia\runtime' --updates '\\nas\home\GhostenUpdates' @args
exit $LASTEXITCODE
