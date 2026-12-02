[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    [Parameter(Mandatory)][ValidateRange(1,2100000000)][int]$VersionCode,
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$PreviousVersion,
    [Parameter(Mandatory)][ValidateRange(1,2100000000)][int]$PreviousVersionCode
)
. "$PSScriptRoot/Enter-Environment.ps1"
$sha = (Get-Git @('rev-parse','HEAD')).Trim()
Assert-CleanCommit $sha
$manifestVersion = [regex]::Match((Get-Content "$script:RepoRoot/pubspec.yaml" -Raw),'(?m)^version:\s*(\d+\.\d+\.\d+)\+(\d+)').Groups
if ([version]$Version -le [version]$PreviousVersion -or $VersionCode -le $PreviousVersionCode -or
    [version]$Version -lt [version]$manifestVersion[1].Value -or $VersionCode -lt [int]$manifestVersion[2].Value) {
    throw 'Version and versionCode must increase over the installed release, and respect pubspec.yaml.'
}
$out = Join-Path $script:RepoRoot "build/releases/apk-$Version-$VersionCode-$($sha.Substring(0,12))"
if (Test-Path -LiteralPath $out) { throw 'Immutable artifact directory already exists.' }
New-Item -ItemType Directory $out | Out-Null
$oldPilot = $env:ORG_GRADLE_PROJECT_tatuzinPilot
$oldJavaOpts = $env:JAVA_OPTS
Push-Location $script:RepoRoot
try {
    $env:ORG_GRADLE_PROJECT_tatuzinPilot = 'true'
    $env:JAVA_OPTS = '-Xmx256m'
    Invoke-Native flutter @('build','apk','--release','--no-pub','--target-platform','android-arm,android-arm64',
        '--build-name',$Version,'--build-number',"$VersionCode",
        "--dart-define=TATUZIN_APP_VERSION=$Version-pilot",'--dart-define=TATUZIN_PILOT=true',
        '--dart-define=TATUZIN_PILOT_OFFICIAL=true','--dart-define=TATUZIN_API_BASE_URL=https://api.tatuzin.com.br/api')
    Assert-CleanCommit $sha
    $apk = Join-Path $script:RepoRoot 'build/app/outputs/flutter-apk/app-release.apk'
    $tools = Join-Path $env:ANDROID_HOME 'build-tools/35.0.0'
    $badging = & "$tools/aapt.exe" dump badging $apk
    if ($LASTEXITCODE -ne 0 -or ($badging -join "`n") -notmatch "package: name='br.com.tatuzin.gestao.pilot2' versionCode='$VersionCode' versionName='$([regex]::Escape($Version))-pilot'") { throw 'Unexpected APK identity/version.' }
    & "$tools/apksigner.bat" verify $apk *> $null
    if ($LASTEXITCODE -eq 0) { throw 'Expected an unsigned APK; private signing stays on the VM.' }
    $candidate = Join-Path $out 'pilot-unsigned.apk'
    Invoke-Native "$tools/zipalign.exe" @('-P','16','-f','4',$apk,$candidate)
    Invoke-Native "$tools/zipalign.exe" @('-c','-P','16','4',$candidate)
    $hash = (Get-FileHash -LiteralPath $candidate -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Utf8 (Join-Path $out 'SHA256SUMS') "$hash  pilot-unsigned.apk`n"
    $metadata = [ordered]@{sourceCommit=$sha;package='br.com.tatuzin.gestao.pilot2';version=$Version;versionCode=$VersionCode;previousVersion=$PreviousVersion;previousVersionCode=$PreviousVersionCode;api='https://api.tatuzin.com.br/api';sha256=$hash;signing='unsigned';createdUtc=[DateTime]::UtcNow.ToString('o')}
    Write-Utf8 (Join-Path $out 'apk.json') ($metadata | ConvertTo-Json)
    Write-Host "Unsigned, aligned candidate: $candidate (SHA256 $hash)"
} finally { Pop-Location; $env:ORG_GRADLE_PROJECT_tatuzinPilot=$oldPilot; $env:JAVA_OPTS=$oldJavaOpts }
