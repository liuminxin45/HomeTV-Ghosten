param([switch]$SkipPub)
$ErrorActionPreference = 'Stop'
$sdk = Join-Path $env:LOCALAPPDATA 'HomeTV'
$tools = Join-Path (Split-Path $PSScriptRoot) 'HomeTV-build'
$before = @{}
Push-Location $PSScriptRoot
try {
    foreach ($item in 'JAVA_HOME','ANDROID_HOME','ANDROID_SDK_ROOT','GRADLE_USER_HOME','FLUTTER_ROOT','Path',
             'ORG_GRADLE_PROJECT_HOMETVSIGNING','ORG_GRADLE_PROJECT_LIVINGPREVIEW',
             'ORG_GRADLE_PROJECT_LABPREVIEW','FLUTTER_SUPPRESS_ANALYTICS') {
        $before[$item] = [Environment]::GetEnvironmentVariable($item)
    }
    $env:JAVA_HOME = Join-Path $sdk 'jdk-17.0.21.1+2'
    $env:ANDROID_HOME = $env:ANDROID_SDK_ROOT = $sdk
    $env:GRADLE_USER_HOME = Join-Path $sdk 'cache'
    $env:FLUTTER_ROOT = Join-Path $tools 'flutter'
    $env:Path = "$env:FLUTTER_ROOT\bin;$env:JAVA_HOME\bin;$env:Path"
    $env:ORG_GRADLE_PROJECT_HOMETVSIGNING = $env:ORG_GRADLE_PROJECT_LIVINGPREVIEW = $env:ORG_GRADLE_PROJECT_LABPREVIEW = '1'
    $env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
    if (!$SkipPub) {
        flutter pub get --offline --enforce-lockfile
        if ($LASTEXITCODE) { throw 'Dependency validation failed' }
    }
    $aar = Join-Path $tools 'native-deps\lib-api-release.aar'
    $dst = Join-Path $PSScriptRoot 'build\api\cache\lib-api-release.aar'
    if ((Get-FileHash -LiteralPath $aar).Hash -ne '8e186f2dff37949fffc7edaae2a6c0a1a23335aa4a4b6841ce104ba87c359d55') {
        throw 'Unexpected Ghosten dependency'
    }
    New-Item -Force -ItemType Directory -Path (Split-Path $dst) | Out-Null
    Copy-Item -LiteralPath $aar -Destination $dst -Force
    flutter build apk --no-pub --release --flavor lab --target=lib/main_lab.dart --target-platform=android-arm --build-name=3.16.0 --build-number=24
    if ($LASTEXITCODE) { throw 'Lab build failed' }
    python -B tools/living_fonts.py --apk 'build/app/outputs/flutter-apk/app-lab-release.apk'
    if ($LASTEXITCODE) { throw 'Lab fonts differ from approved assets' }
    python -B tools/tv_lab_device.py
    if ($LASTEXITCODE) { throw 'Lab artifact rejected' }
} finally {
    foreach ($key in $before.Keys) { [Environment]::SetEnvironmentVariable($key, $before[$key]) }
    Pop-Location
}
