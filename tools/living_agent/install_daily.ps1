param(
    [ValidateSet('follow','recent','library')][string]$Scope='follow',
    [ValidatePattern('^([01][0-9]|2[0-3]):[0-5][0-9]$')][string]$At='18:30'
)
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'GhostenTV'
$root=Join-Path $base 'living-agent-v1'
$python=Join-Path $base 'agent-venv\Scripts\pythonw.exe'
$desktop=Join-Path (Split-Path (Get-Command python.exe).Source) 'pythonw.exe'
$user=[Security.Principal.WindowsIdentity]::GetCurrent().Name
$codex=(Get-Command codex.exe).Source
if(!(Test-Path -LiteralPath $python) -or !(Test-Path -LiteralPath $desktop) -or !(Test-Path -LiteralPath "$root\config.json")){throw 'Run the existing TV pairing installer first.'}
$jobs=@(
    @('Ghosten TV - Codex Follow',$python,(Join-Path $PSScriptRoot 'daily.py'),' run',$At),
    @('Ghosten TV - Artwork',$desktop,(Join-Path (Split-Path $PSScriptRoot) 'visual_publish.py'),'','07:40')
)
$principal=New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings=New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 3) -RestartCount 2 -RestartInterval (New-TimeSpan -Minutes 25)
Set-Content -LiteralPath "$root\daily-scope.new" -Value $Scope -Encoding ascii
[System.IO.File]::Move("$root\daily-scope.new","$root\daily-scope",$true)
foreach($job in $jobs){
    $file=(Resolve-Path -LiteralPath $job[2]).Path
    $arg='-B -X utf8 "'+$file+'"'+$job[3]
    $action=New-ScheduledTaskAction -Execute $job[1] -Argument $arg -WorkingDirectory (Split-Path $file)
    $trigger=New-ScheduledTaskTrigger -Daily -At $job[4]
    Register-ScheduledTask -TaskName $job[0] -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force|Out-Null
    Get-ScheduledTaskInfo -TaskName $job[0]|Select-Object TaskName,NextRunTime
}
