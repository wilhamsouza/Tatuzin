# Dot-source: . .\scripts\windows\Enter-Environment.ps1
. "$PSScriptRoot/Common.ps1"
$settings = Join-Path $script:RepoRoot '.windows.local.json'
if (!(Test-Path -LiteralPath $settings)) { throw 'Copy docs/examples/windows.local.example.json to .windows.local.json and set installed tool paths.' }
$script:WindowsSettings = Get-Content -LiteralPath $settings -Raw | ConvertFrom-Json
$env:JAVA_HOME = $script:WindowsSettings.JavaHome
$env:ANDROID_HOME = $script:WindowsSettings.AndroidHome
$env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
$env:GRADLE_USER_HOME = Join-Path $script:RepoRoot '.local/gradle-home'
$paths = @(
    (Join-Path $script:WindowsSettings.FlutterRoot 'bin'),
    (Join-Path $env:JAVA_HOME 'bin'),
    (Join-Path $env:ANDROID_HOME 'platform-tools'),
    (Join-Path $env:ANDROID_HOME 'cmdline-tools/latest/bin'),
    $script:WindowsSettings.GitHubCliBin,
    (Join-Path $script:WindowsSettings.PostgresRoot 'bin')
)
$env:Path = ($paths -join ';') + ';' + $env:Path
New-Item -ItemType Directory -Force $env:GRADLE_USER_HOME | Out-Null
$gradleConfig = Join-Path $env:GRADLE_USER_HOME 'gradle.properties'
if (!(Test-Path -LiteralPath $gradleConfig)) {
    Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'docs/examples/gradle-low-memory.properties') -Destination $gradleConfig
}
# Scope tool selection and memory limits to this terminal/project; preserve other projects.
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
$env:DART_SUPPRESS_ANALYTICS = 'true'
# Flutter's configured JDK takes precedence over JAVA_HOME. Isolate only Flutter's
# APPDATA during invocation so an existing global JDK 21 setting is preserved.
$env:TATUZIN_FLUTTER_BIN = Join-Path $script:WindowsSettings.FlutterRoot 'bin/flutter.bat'
$env:TATUZIN_FLUTTER_APPDATA = Join-Path $script:RepoRoot '.local/flutter-settings'
New-Item -ItemType Directory -Force $env:TATUZIN_FLUTTER_APPDATA | Out-Null
Write-Utf8 (Join-Path $env:TATUZIN_FLUTTER_APPDATA '.flutter_settings') (@{'jdk-dir'=$env:JAVA_HOME;'android-sdk'=$env:ANDROID_HOME} | ConvertTo-Json)
function global:flutter {
    $previousAppData = $env:APPDATA
    try {
        $env:APPDATA = $env:TATUZIN_FLUTTER_APPDATA
        & $env:TATUZIN_FLUTTER_BIN @args
        $global:LASTEXITCODE = $LASTEXITCODE
    } finally { $env:APPDATA = $previousAppData }
}
