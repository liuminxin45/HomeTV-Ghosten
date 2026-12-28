param(
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9_.:-]+$')][string]$Device
)
$ErrorActionPreference='Stop'
$root = Split-Path $PSScriptRoot
$python = (Get-Command pythonw.exe -CommandType Application).Source
$taskName = 'Ghosten TV - Isolated Lab'
$scriptPath = Join-Path $PSScriptRoot 'tv_lab.py'
$arguments = '-B "' + $scriptPath + '" tick --device ' + $Device
$previous = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($previous -and (($previous.Actions.Count -ne 1) -or $previous.Actions[0].Arguments -notlike ('*"' + $scriptPath + '" tick --device *'))) {
    throw 'Task name is already in use by a different program.'
}
$action = New-ScheduledTaskAction -Execute $python -Argument $arguments -WorkingDirectory $root
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes 5)
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 4) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
$principal = New-ScheduledTaskPrincipal -UserId ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description 'Only service queued Ghosten idle jobs. Never wake the TV or automatically claim a foreground test.' -Force | Select-Object TaskName,State
