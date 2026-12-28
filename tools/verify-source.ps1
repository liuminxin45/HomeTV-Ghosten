# Run from a restored checkout. No ADB, NAS deployment or cloud credentials.
[CmdletBinding()]
param(
    [switch]$PythonOnly,
    [switch]$Preview
)
$ErrorActionPreference = 'Stop'
if ($Preview -and $PythonOnly) { throw '-Preview requires Flutter.' }
function Invoke-GhostenCheck([string]$File, [string[]]$Arguments) {
    Write-Host "+ $File $($Arguments -join ' ')"
    & $File @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$File failed with code $LASTEXITCODE" }
}
Push-Location (Split-Path -Parent $PSScriptRoot)
try {
    $py = @('-B', '-X', 'utf8')
    $unit = $py + @('-m','unittest')
    Invoke-GhostenCheck python ($py + @('tools/trial_schema.py', '--check'))
    Invoke-GhostenCheck python ($py + 'tools/living_fonts.py')
    $tests = @(Get-ChildItem -File tools/test_*.py | Sort-Object Name | ForEach-Object { "tools.$($_.BaseName)" })
    if (!$tests.Count) { throw 'Missing host test files.' }
    Invoke-GhostenCheck python ($unit + $tests)
    foreach ($suite in @('living_agent', 'living_cache', 'living_live')) {
        Invoke-GhostenCheck python ($unit + @('discover', '-s', "tools/$suite"))
    }
    Push-Location companion
    try {
        Invoke-GhostenCheck python ($unit + @('test_serve', 'test_publish_nas', 'test_nas_feed'))
    } finally { Pop-Location }
    if (!$PythonOnly) {
        Invoke-GhostenCheck dart @('analyze','lib/pages_tv/living','lib/main_living.dart','test')
        Invoke-GhostenCheck flutter @('test','--no-pub','--flavor','living','-r','expanded','--dart-define=LIVE_CATALOG=true','--concurrency=3')
        if ($Preview) { Invoke-GhostenCheck python ($py + @('tools/tv_lab.py','preview')) }
    }
    Write-Host 'Selected local checks completed.'
} finally { Pop-Location }
