param(
    [ValidateRange(20410,2100000000)][int]$Code = 20412,
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version = '1.2.0',
    [string]$Player,
    [string]$Living,
    [switch]$LocalOnly,
    [switch]$Offline
)
$ErrorActionPreference='Stop'
# Local storage policy. Portable checkouts do not depend on this machine.
$governor = 'D:\Tools\DevStorage\storage.py'
if (Test-Path -LiteralPath $governor -PathType Leaf) {
    & python.exe -B -X utf8 $governor preflight --apply
    if ($LASTEXITCODE) { throw 'Storage check failed. See D:\Tools\DevStorage\latest.json.' }
}
$root = "$env:LOCALAPPDATA\HomeTV"
$env:JAVA_HOME = Join-Path $root 'jdk-17.0.21.1+2'
$env:ANDROID_HOME = $root
$env:ANDROID_SDK_ROOT = $root
$env:GRADLE_USER_HOME = Join-Path $root 'cache'
$env:Path = "$env:JAVA_HOME\bin;$env:Path"
$gradle = Join-Path $root 'gradle-8.10.2\bin\gradle.bat'
$options = @("-PassistantCode=$Code","-PassistantVersion=$Version")
if ($Offline) { $options += '--offline' }
$playerArgs = @()
if ($Player) { $playerArgs = @('--player', (Resolve-Path -LiteralPath $Player).ProviderPath) }
$livingArgs = @()
if ($Living) {
    if ($Living -notmatch '^(?:[a-zA-Z]:[\\/]|\\\\)') { throw 'Use an absolute path for -Living' }
    $livingArgs = @('--living', (Resolve-Path -LiteralPath $Living).ProviderPath)
    $options += '-PembedLiving=true'
} else {
    $options += '-PembedLiving=false'
}
Push-Location $PSScriptRoot
try {
    python bundle_living.py @livingArgs
    if ($LASTEXITCODE) { throw 'Living APK preparation failed' }
    & $gradle @options :app:assembleRelease :app:testReleaseUnitTest
    if ($LASTEXITCODE) { throw 'Release build or tests failed' }
    python bundle_living.py --check @livingArgs
    if ($LASTEXITCODE) { throw 'Embedded living APK verification failed' }
    python -m unittest test_serve test_publish_nas test_nas_feed
    if ($LASTEXITCODE) { throw 'Server tests failed' }
    python serve.py --verify-only @playerArgs
    if ($LASTEXITCODE) { throw 'Release verification failed' }
    if (!$LocalOnly) {
        python publish_nas.py --destination '\\nas\home\GhostenUpdates' @playerArgs
        if ($LASTEXITCODE) { throw 'NAS publication failed' }
    }
} finally { Pop-Location }
