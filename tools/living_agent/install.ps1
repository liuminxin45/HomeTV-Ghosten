# Run explicitly in a normal per-user PowerShell. No system service or firewall changes.
[CmdletBinding()]
param(
    [string]$HomeAddress,
    [string]$Serial,
    [string]$Owner = '家庭',
    [string]$Adb = 'adb',
    [string]$Python = 'python',
    [switch]$Identify, [switch]$AutoApply,
    [switch]$Management, [switch]$Metadata, [switch]$Titles, [switch]$ImportShares,
    [switch]$Uninstall,
    [switch]$ExistingPair
)
$ErrorActionPreference = 'Stop'
$envRoot = Join-Path $env:LOCALAPPDATA 'GhostenTV\agent-venv'
$runtime = Join-Path $envRoot 'Scripts\python.exe'
$hidden = Join-Path $envRoot 'Scripts\pythonw.exe'
$entry = Join-Path $PSScriptRoot 'agent.py'
$shortcut = Join-Path ([Environment]::GetFolderPath('Startup')) 'Ghosten TV Agent.lnk'
$runtimeState = Join-Path $env:LOCALAPPDATA 'GhostenTV\living-agent-v1\config.json'
function Invoke-LivingAgent {
    & $runtime -X utf8 -B $entry @args
    if ($LASTEXITCODE -ne 0) { throw 'Ghosten Agent failed' }
}
if ($Uninstall) {
    if (Test-Path -LiteralPath $shortcut) { Remove-Item -LiteralPath $shortcut }
    if (Test-Path -LiteralPath $runtimeState) {
        if ($Serial) { Invoke-LivingAgent revoke --adb $Serial --adb-bin $Adb }
        else { Invoke-LivingAgent revoke }
    }
    Write-Output 'Removed user startup and revoked pairing. Local venv and disabled state retained.'
    return
}
if ($AutoApply -and !$Identify) { throw 'AutoApply requires Identify' }
if ($Titles -and !$Management) { throw 'Titles requires Management' }
if (!$ExistingPair -and (!$Serial -or !$HomeAddress)) { throw 'HomeAddress and Serial required for new pair' }
if (!(Test-Path -LiteralPath $runtime)) {
    & $Python -m venv $envRoot
    if ($LASTEXITCODE -ne 0) { throw 'venv failed' }
}
& $runtime -m pip install --disable-pip-version-check -r (Join-Path $PSScriptRoot 'requirements.txt')
if ($LASTEXITCODE -ne 0) { throw 'dependency installation failed' }
if (!$ExistingPair) {
    Invoke-LivingAgent init --host $HomeAddress --owner $Owner --adb $Serial --adb-bin $Adb
}
$options = @('allow')
if ($Management) { $options += '--management' }
if ($Titles) { $options += '--titles' }
if ($Metadata) { $options += '--metadata' }
if ($Identify) { $options += '--identify' }
if ($AutoApply) { $options += '--auto-apply' }
if ($ImportShares) { $options += '--import-shares' }
# Routine maintenance on an existing pairing keeps its saved grants.
# Explicit switches still replace the full set, including an explicit :$false.
$grantArgs = 'Management','Titles','Metadata','Identify','AutoApply','ImportShares'
$changePermissions = @($grantArgs | Where-Object { $PSBoundParameters.ContainsKey($_) }).Count -gt 0
if (!$ExistingPair -or $changePermissions) {
    Invoke-LivingAgent @options
}
$serviceArgs = '-X utf8 -B "' + $entry + '" serve'
$launcher = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
$launcher.TargetPath = $hidden
$launcher.Arguments = $serviceArgs
$launcher.WorkingDirectory = $PSScriptRoot
$launcher.WindowStyle = 7
$launcher.Save()
& $runtime -B $entry status 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) {
    $process = Start-Process -WindowStyle Hidden -FilePath $hidden -ArgumentList $serviceArgs -WorkingDirectory $PSScriptRoot -PassThru
    Start-Sleep -Seconds 3
    if ($process.HasExited) { throw 'Agent startup failed' }
}
for ($i=0; $i -lt 15; $i++) {
    & $runtime -B $entry status 2>$null
    if ($LASTEXITCODE -eq 0) { return }
    Start-Sleep -Seconds 2
}
throw 'Unable to reach local Agent'
