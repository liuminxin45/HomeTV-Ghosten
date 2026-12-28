param(
    [Parameter(Mandatory=$true)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    [Parameter(Mandatory=$true)][ValidateRange(10,2100000000)][int]$Code,
    [switch]$SkipPub
)
$ErrorActionPreference='Stop'
$root = "$env:LOCALAPPDATA\HomeTV"
$tools = Join-Path (Split-Path $PSScriptRoot) 'HomeTV-build'
$env:JAVA_HOME = Join-Path $root 'jdk-17.0.21.1+2'
$env:ANDROID_HOME = $root
$env:ANDROID_SDK_ROOT = $root
$env:GRADLE_USER_HOME = Join-Path $root 'cache'
$env:FLUTTER_ROOT = Join-Path $tools 'flutter'
$env:Path = "$env:FLUTTER_ROOT\bin;$env:JAVA_HOME\bin;$root\platform-tools;$env:Path"
$originalSigning = $env:ORG_GRADLE_PROJECT_HOMETVSIGNING
$env:ORG_GRADLE_PROJECT_HOMETVSIGNING='1'
$env:FLUTTER_SUPPRESS_ANALYTICS='true'
Push-Location $PSScriptRoot
try {
    if (!$SkipPub) {
        flutter pub get --enforce-lockfile
        if ($LASTEXITCODE) { throw 'Dependency resolution failed' }
    }
    $aar = Join-Path $tools 'native-deps\lib-api-release.aar'
    if (Test-Path -LiteralPath $aar) {
        if ((Get-FileHash $aar).Hash -ne '8e186f2dff37949fffc7edaae2a6c0a1a23335aa4a4b6841ce104ba87c359d55') {
            throw 'Unexpected Ghosten API artifact'
        }
        New-Item -ItemType Directory -Force build\api\cache | Out-Null
        Copy-Item -LiteralPath $aar -Destination build\api\cache\lib-api-release.aar -Force
    }
    $date = Get-Date -Format 'yyyy-MM-dd'
    flutter build apk --no-pub --release --flavor tv --target=lib/main_tv.dart --target-platform=android-arm "--build-name=$Version" "--build-number=$Code" "--dart-define=BUILD_VERSION=$Version" "--dart-define=BUILD_DATE=$date"
    if ($LASTEXITCODE) { throw 'Flutter TV build failed' }
    python serve.py --verify-only --expect $Version $Code
    if ($LASTEXITCODE) { throw 'HomeTV verification failed' }
    Copy-Item -LiteralPath build\app\outputs\flutter-apk\app-tv-release.apk -Destination "$root\Ghosten-Player-TV-$Version-$Code.apk" -Force
} finally {
    $env:ORG_GRADLE_PROJECT_HOMETVSIGNING = $originalSigning
    Pop-Location
}
