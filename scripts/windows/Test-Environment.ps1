[CmdletBinding()]
param([switch]$RequireDevice)
. "$PSScriptRoot/Enter-Environment.ps1"
$failures = @()
foreach ($tool in @('git','gh','flutter','dart','java','javac','node','npm.cmd','adb','psql','pg_ctl','ssh','scp','tar.exe')) {
    if (!(Get-Command $tool -ErrorAction SilentlyContinue)) { $failures += "Missing: $tool" }
}
if ($failures.Count) { throw ($failures -join "`n") }
$machine = (& flutter --version --machine | Out-String)
if ($LASTEXITCODE) { throw 'Flutter check failed.' }
$jsonStart = $machine.IndexOf('{')
if ($jsonStart -lt 0) { throw 'Flutter returned no version JSON.' }
$flutter = $machine.Substring($jsonStart) | ConvertFrom-Json
if ($flutter.frameworkVersion -ne (Get-Content "$script:RepoRoot/.flutter-version").Trim()) { $failures += 'Wrong Flutter version.' }
if ((& node --version).TrimStart('v') -ne (Get-Content "$script:RepoRoot/.node-version").Trim()) { $failures += 'Wrong Node version.' }
$javaVersion = (& javac -version 2>&1 | Out-String)
if ($javaVersion -notmatch 'javac 17\.') { $failures += 'JDK 17 required.' }
if ((& psql --version) -notmatch 'PostgreSQL\) 16\.') { $failures += 'PostgreSQL 16 required.' }
foreach ($part in @('platforms/android-36/android.jar','build-tools/35.0.0/apksigner.bat','build-tools/35.0.0/aapt.exe','build-tools/35.0.0/zipalign.exe','ndk/28.2.13676358/source.properties')) {
    if (!(Test-Path (Join-Path $env:ANDROID_HOME $part))) { $failures += "Android SDK missing: $part" }
}
Invoke-Native git @('--version')
Invoke-Native gh @('--version')
Invoke-Native npm.cmd @('--version')
Invoke-Native dart @('--version')
Invoke-Native adb @('devices')
$devices = & adb devices
if ($RequireDevice -and !($devices -match '\sdevice$')) { $failures += 'Connect/unlock a physical Android and authorize USB debugging.' }
Write-Host "Flutter $($flutter.frameworkVersion); JDK 17; Node pinned; PostgreSQL 16."
if ($failures.Count) { throw ($failures -join "`n") }
