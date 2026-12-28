param(
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version = '3.16.9',
    [ValidateRange(1,2100000000)][int]$Code = 103,
    [switch]$SkipPub,
    [switch]$Portable,
    [switch]$CachedDependencies,
    [string]$ApiAar
)
$ErrorActionPreference = 'Stop'
# Local storage policy. Portable checkouts do not depend on this machine.
$governor = 'D:\Tools\DevStorage\storage.py'
if (!$Portable -and (Test-Path -LiteralPath $governor -PathType Leaf)) {
    & python.exe -B -X utf8 $governor preflight --apply
    if ($LASTEXITCODE) { throw 'Storage check failed. See D:\Tools\DevStorage\latest.json.' }
}
$root = Join-Path $env:LOCALAPPDATA 'HomeTV'
$tools = Join-Path (Split-Path $PSScriptRoot) 'HomeTV-build'
if ($Portable) {
    $root = $env:ANDROID_HOME
    if (!$root) { $root = $env:ANDROID_SDK_ROOT }
    if (!$root -or !$env:JAVA_HOME) { throw 'Set ANDROID_HOME and JAVA_HOME (JDK 17) first.' }
    $flutter = $env:FLUTTER_ROOT
    if (!$flutter) { $flutter = Split-Path (Split-Path (Get-Command flutter.bat -CommandType Application).Source) }
    foreach ($file in @("$env:JAVA_HOME\bin\javap.exe", "$env:JAVA_HOME\bin\keytool.exe",
                         "$flutter\bin\flutter.bat", "$root\platforms\android-36\android.jar",
                         "$root\ndk\27.0.12077973\source.properties", "$root\build-tools\35.0.0\aapt.exe")) {
        if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing $file. See README.md." }
    }
} elseif ($ApiAar -or $CachedDependencies) {
    throw 'Use -Portable with -ApiAar or -CachedDependencies.'
}
if ($ApiAar) { $ApiAar = (Resolve-Path -LiteralPath $ApiAar).Path }
$buildTools = Join-Path $root 'build-tools\35.0.0'
$aapt = Join-Path $buildTools 'aapt.exe'
$apk = Join-Path $PSScriptRoot 'build\app\outputs\flutter-apk\app-living-release.apk'
$archiveDir = if ($Portable) { Join-Path $PSScriptRoot 'build\dist' } else { Join-Path $tools 'releases' }
New-Item -ItemType Directory -Force -Path $archiveDir | Out-Null
$output = Join-Path $archiveDir "Ghosten-Living-$Version-$Code.apk"
$saved = @{}
foreach ($key in 'JAVA_HOME','ANDROID_HOME','ANDROID_SDK_ROOT','GRADLE_USER_HOME','FLUTTER_ROOT','Path',
                 'ORG_GRADLE_PROJECT_HOMETVSIGNING','ORG_GRADLE_PROJECT_LIVINGPREVIEW',
                 'ORG_GRADLE_PROJECT_LABPREVIEW','FLUTTER_SUPPRESS_ANALYTICS') {
    $saved[$key] = [Environment]::GetEnvironmentVariable($key)
}

Push-Location $PSScriptRoot
try {
    if ($Portable) {
        $env:FLUTTER_ROOT = $flutter
    } else {
        $env:JAVA_HOME = Join-Path $root 'jdk-17.0.21.1+2'
        $env:GRADLE_USER_HOME = Join-Path $root 'cache'
        $env:FLUTTER_ROOT = Join-Path $tools 'flutter'
    }
    $env:ANDROID_HOME = $root
    $env:ANDROID_SDK_ROOT = $root
    $env:Path = "$env:FLUTTER_ROOT\bin;$env:JAVA_HOME\bin;$env:Path"
    $env:ORG_GRADLE_PROJECT_HOMETVSIGNING = '1'
    $env:ORG_GRADLE_PROJECT_LIVINGPREVIEW = '1'
    $env:ORG_GRADLE_PROJECT_LABPREVIEW = '0'
    $env:FLUTTER_SUPPRESS_ANALYTICS = 'true'

    if (!$SkipPub) {
        $flags = @('--enforce-lockfile')
        if (!$Portable -or $CachedDependencies) { $flags += '--offline' }
        flutter pub get @flags
        if ($LASTEXITCODE) { throw 'Dependency resolution failed. Keep pubspec.lock and check SDK, cache and network access.' }
    }
    python -B -X utf8 tools/living_fonts.py
    if ($LASTEXITCODE) { throw 'Living font coverage failed' }
    # The upstream Android project still links the API AAR even with its plugin disabled.
    $cached = Join-Path $PSScriptRoot 'build\api\cache\lib-api-release.aar'
    $expectedAar = '8e186f2dff37949fffc7edaae2a6c0a1a23335aa4a4b6841ce104ba87c359d55'
    $aar = if ($Portable) { $ApiAar } else { Join-Path $tools 'native-deps\lib-api-release.aar' }
    if (!$aar -or (!$Portable -and !(Test-Path -LiteralPath $aar))) { $aar = $cached }
    $download = $null
    try {
        if (!(Test-Path -LiteralPath $aar -PathType Leaf)) {
            if (!$Portable -or $CachedDependencies) { throw 'Missing lib-api-release.aar. See README.md for -ApiAar.' }
            $download = [IO.Path]::GetTempFileName()
            $uri = 'https://github.com/GhostenEditor/Ghosten-Player-flutter-packages/releases/download/v0.0.10/lib-api-release.aar'
            Invoke-WebRequest -Uri $uri -OutFile $download -UseBasicParsing -TimeoutSec 180
            $aar = $download
        }
        if ((Get-FileHash -LiteralPath $aar -Algorithm SHA256).Hash -ne $expectedAar) {
            throw 'Unexpected Ghosten API artifact. Check the SHA-256 and pass the verified file via -Portable -ApiAar.'
        }
        if ($aar -ne $cached) {
            New-Item -ItemType Directory -Force (Split-Path $cached) | Out-Null
            Copy-Item -LiteralPath $aar -Destination $cached -Force
        }
    } finally {
        if ($download) { Remove-Item -LiteralPath $download -Force -ErrorAction SilentlyContinue }
    }

    $date = Get-Date -Format 'yyyy-MM-dd'
    flutter build apk --no-pub --release --flavor living '--target=lib/main_living.dart' --target-platform=android-arm "--build-name=$Version" "--build-number=$Code" "--dart-define=BUILD_VERSION=$Version" "--dart-define=BUILD_DATE=$date"
    if ($LASTEXITCODE) { throw 'Flutter living preview build failed' }

    # Media3 LoadControl supplies throwing Java default methods. A Kotlin
    # "by" delegation compiled and signed without implementing them in 56-58.
    # Inspect the emitted class, not the source signature, before distribution.
    $classes = Join-Path $PSScriptRoot 'build\video_player\tmp\kotlin-classes\release'
    $control = & "$env:JAVA_HOME\bin\javap.exe" -classpath $classes com.ghosten.videoplayer.LivingLoadControl
    if ($LASTEXITCODE -or !($control -match 'LivingLoadControl extends androidx\.media3\.exoplayer\.DefaultLoadControl\b') -or
        !($control -match 'shouldContinueLoading\(androidx\.media3\.exoplayer\.LoadControl\$Parameters\)')) {
        throw 'Review concrete Media3 load-control callbacks before releasing a new player.'
    }
    # Inspect the APK itself. Only copy a verified, standalone TV preview to local storage.
    $certs = & "$env:JAVA_HOME\bin\java.exe" -jar "$buildTools\lib\apksigner.jar" verify --print-certs $apk
    if ($LASTEXITCODE) { throw 'APK signature verification failed' }
    $signers = @($certs -match '^Signer #\d+ certificate SHA-256 digest:')
    $expectedSigner = 'e020eeb79cf150c08885b7f079bd2a7cf0eeb2893bb864a6c1cd11d123ed72b3'
    if ($Portable) {
        # AGP creates the local development signing key on the first build.
        # Verify against its public certificate, never a digest taken from the APK.
        $androidUser = $env:ANDROID_USER_HOME
        if (!$androidUser) { $androidUser = Join-Path $HOME '.android' }
        $store = Join-Path $androidUser 'debug.keystore'
        $der = Join-Path $archiveDir ("signer-" + [guid]::NewGuid().ToString('N') + ".der")
        try {
            & "$env:JAVA_HOME\bin\keytool.exe" -exportcert -alias AndroidDebugKey -keystore $store -storepass android -file $der
            if ($LASTEXITCODE) { throw "Cannot verify the Android development signing key at $store" }
            $expectedSigner = (Get-FileHash -LiteralPath $der -Algorithm SHA256).Hash.ToLowerInvariant()
        } finally {
            Remove-Item -LiteralPath $der -Force -ErrorAction SilentlyContinue
        }
    }
    if ($signers.Count -ne 1 -or !$signers[0].EndsWith("digest: $expectedSigner")) {
        throw 'Unexpected APK signing certificate'
    }
    $report = & $aapt dump badging $apk
    if ($LASTEXITCODE) { throw 'Cannot read APK identity' }
    $identity = "package: name='local.ghosten.living' versionCode='$Code' versionName='$Version'"
    if (!($report -clike "$identity*") -or ($report -match '^application-debuggable') -or
        !($report -clike "leanback-launchable-activity: name='com.ghosten.player.LivingActivity'*")) {
        throw 'Unexpected package, version, build type or TV activity'
    }
    $manifest = & $aapt dump xmltree $apk AndroidManifest.xml
    $lab = ($manifest -join "\n") -split 'E: provider ' | Where-Object { $_ -match 'local\.ghosten\.lab\.LabProvider' }
    if (!$lab -or $lab -notmatch 'android\.permission\.DUMP' -or $lab -notmatch '":lab"' -or
            $lab -notmatch 'local\.ghosten\.living\.lab"' -or $lab -notmatch 'grantUriPermissions.*0x0') {
        throw 'Missing scoped lab process or incorrect provider boundary.'
    }
    if (!(Test-Path -LiteralPath (Join-Path $PSScriptRoot 'build\app\tmp\kotlin-classes\livingRelease\local\ghosten\lab\LabProvider.class'))) {
        throw 'Missing headless lab provider class.'
    }
    $permissions = @($report -match '^uses-permission')
    if ($LASTEXITCODE -or !($manifest -match '^\s*E: manifest\b') -or $permissions.Count -ne 2 -or
        $permissions -cnotcontains "uses-permission: name='android.permission.INTERNET'" -or
        $permissions -cnotcontains "uses-permission: name='android.permission.RECORD_AUDIO'" -or
        !($report -cmatch "^\s*uses-feature-not-required: name='android\.hardware\.microphone'\s*$")) {
        throw 'The living client must request only network and recording access with an optional microphone'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($apk)
    try {
        foreach ($font in 'regular.otf','chinese.otf','titles.otf','latin400.ttf','latin500.ttf','latin700.ttf','symbols0.ttf','symbols1.ttf','noto-license.txt','symbols-license.txt','roboto-license.txt') {
            if (!$archive.GetEntry("assets/flutter_assets/assets/living/$font")) { throw "Missing living resource $font" }
        }
        if (!$archive.GetEntry('assets/flutter_assets/assets/living/cinema.json')) { throw 'Missing open cinema catalog' }
        if (!$archive.GetEntry('assets/flutter_assets/assets/living/hongguo.json')) { throw 'Missing community drama catalog' }
        if (!$archive.GetEntry('assets/flutter_assets/assets/living/public_catalog.json.gz')) { throw 'Missing public artwork and search catalog' }
        foreach ($name in 'sintel','spring','wingit','charge','coffeerun','bunny','orbit','dawn','rain','titles','chinese') {
            $ext = if ($name -in 'orbit','dawn','rain') { 'm4a' } elseif ($name -in 'titles','chinese') { 'otf' } else { 'mp4' }
            $entry = $archive.GetEntry("assets/flutter_assets/assets/living/$name.$ext")
            if (!$entry -or $entry.Length -le 0) { throw "Preview asset missing: $name.$ext" }
        }
        $libs = $archive.Entries.FullName -cmatch '^lib/[^/]+/'
        if (($libs -cnotmatch '^lib/armeabi-v7a/') -or $libs -cnotcontains 'lib/armeabi-v7a/libapp.so' -or
            $libs -cnotcontains 'lib/armeabi-v7a/libflutter.so') {
            throw 'Expected a single armeabi-v7a ABI with the Flutter runtime and app'
        }
    } finally { $archive.Dispose() }
    python -B -X utf8 tools/living_fonts.py --apk $apk
    if ($LASTEXITCODE) { throw 'Release fonts differ from approved assets' }
    Copy-Item -LiteralPath $apk -Destination $output -Force
    Get-FileHash -LiteralPath $output -Algorithm SHA256
} finally {
    foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) }
    Pop-Location
}
