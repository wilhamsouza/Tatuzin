# Exercise publication guards in a disposable Git fixture; no network or services.
[CmdletBinding()]
param()
. "$PSScriptRoot/Common.ps1"
$fixture = Join-Path $script:RepoRoot ('build/windows-script-tests/fixture space ' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force (Join-Path $fixture 'scripts') | Out-Null
Copy-Item -LiteralPath $PSScriptRoot -Destination (Join-Path $fixture 'scripts/windows') -Recurse
New-Item -ItemType Directory -Force (Join-Path $fixture 'docs/examples') | Out-Null
Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'docs/examples/gradle-low-memory.properties') -Destination (Join-Path $fixture 'docs/examples/gradle-low-memory.properties')
$fake = Join-Path $fixture '.test-tools'
New-Item -ItemType Directory $fake | Out-Null
foreach ($tool in @('ssh','scp','gh','flutter')) {
    Write-Utf8 (Join-Path $fake "$tool.cmd") "@echo off`necho Unexpected external operation > `"%~dp0remote-invoked`"`nexit /b 71`n"
}
$settings = @{FlutterRoot=$fake;JavaHome=$fake;AndroidHome=$fake;GitHubCliBin=$fake;PostgresRoot=$fake}
Write-Utf8 (Join-Path $fixture '.windows.local.json') ($settings | ConvertTo-Json)
Write-Utf8 (Join-Path $fixture '.gitignore') "build/`n.local/`n.windows.local.json`n.test-tools/`n"
Write-Utf8 (Join-Path $fixture '.flutter-version') '3.41.9'
Write-Utf8 (Join-Path $fixture '.node-version') '24.14.1'
Write-Utf8 (Join-Path $fixture 'pubspec.yaml') "version: 1.0.10+15`n"
Invoke-Native git @('-C',$fixture,'init','--quiet')
Invoke-Native git @('-C',$fixture,'config','core.autocrlf','false')
Invoke-Native git @('-C',$fixture,'add','scripts','docs','.gitignore','.flutter-version','.node-version','pubspec.yaml')
Invoke-Native git @('-C',$fixture,'-c','user.name=Tatuzin script test','-c','user.email=test@example.invalid','commit','--quiet','-m','fixture base')
$base = (& git -C $fixture rev-parse HEAD).Trim()
New-Item -ItemType Directory -Force (Join-Path $fixture 'backend/src') | Out-Null
Write-Utf8 (Join-Path $fixture 'backend/src/fixture.ts') '// fixture'
Invoke-Native git @('-C',$fixture,'add','backend/src/fixture.ts')
Invoke-Native git @('-C',$fixture,'-c','user.name=Tatuzin script test','-c','user.email=test@example.invalid','commit','--quiet','-m','fixture backend change')
$sha = (& git -C $fixture rev-parse HEAD).Trim()
$runner = (Get-Process -Id $PID).Path
$scripts = Join-Path $fixture 'scripts/windows'
Invoke-Native $runner @('-NoProfile','-File',"$scripts/Prepare-Release.ps1",'-BaseSha',$base)
$manifestPath = (Get-ChildItem -LiteralPath (Join-Path $fixture 'build/releases') -Recurse -Filter release.json | Select-Object -First 1).FullName
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
if (@($manifest.components).Count -ne 1 -or $manifest.components[0] -ne 'backend') { throw 'Component detection failed.' }
Invoke-Native $runner @('-NoProfile','-File',"$scripts/Publish-Backend.ps1",'-Manifest',$manifestPath)
$ErrorActionPreference = 'Continue' # Expected native stderr is an ErrorRecord on PS 5.1.
& $runner -NoProfile -File "$scripts/Publish-Backend.ps1" -Manifest $manifestPath -Execute -AuthorizationSha ('0'*40) *> (Join-Path $fixture 'build/authorization-rejection.log')
if ($LASTEXITCODE -eq 0) { throw 'Mismatched authorization was accepted.' }
if ((Get-Content (Join-Path $fixture 'build/authorization-rejection.log') -Raw) -notmatch 'Explicit authorization') { throw 'Wrong authorization rejection reason.' }
& $runner -NoProfile -File "$scripts/Publish-Web.ps1" -Manifest $manifestPath -Component owner *> (Join-Path $fixture 'build/unchanged-rejection.log')
if ($LASTEXITCODE -eq 0) { throw 'Unchanged component was accepted.' }
& $runner -NoProfile -File "$scripts/Build-Apk.ps1" -Version 1.0.10 -VersionCode 16 -PreviousVersion 1.0.10 -PreviousVersionCode 15 *> (Join-Path $fixture 'build/apk-version-rejection.log')
if ($LASTEXITCODE -eq 0) { throw 'Unchanged APK version was accepted.' }
if ((Get-Content (Join-Path $fixture 'build/apk-version-rejection.log') -Raw) -notmatch 'Version and versionCode must increase') { throw 'Wrong APK version rejection reason.' }
& $runner -NoProfile -File "$scripts/Build-Apk.ps1" -Version 1.0.11 -VersionCode 15 -PreviousVersion 1.0.10 -PreviousVersionCode 15 *> (Join-Path $fixture 'build/apk-code-rejection.log')
if ($LASTEXITCODE -eq 0) { throw 'Unchanged APK versionCode was accepted.' }
$ErrorActionPreference = 'Stop'
Write-Utf8 (Join-Path $fixture 'owner_web-notes.md') 'fixture documentation'
New-Item -ItemType Directory -Force (Join-Path $fixture 'owner_web/scripts') | Out-Null
Write-Utf8 (Join-Path $fixture 'owner_web/scripts/fixture.sh') '# fixture script'
Invoke-Native git @('-C',$fixture,'add','owner_web-notes.md','owner_web/scripts/fixture.sh')
Invoke-Native git @('-C',$fixture,'-c','user.name=Tatuzin script test','-c','user.email=test@example.invalid','commit','--quiet','-m','fixture docs and script only')
Invoke-Native $runner @('-NoProfile','-File',"$scripts/Prepare-Release.ps1",'-BaseSha',$sha)
$docsSha = (& git -C $fixture rev-parse HEAD).Trim()
$docsPlan = @(Get-ChildItem -LiteralPath (Join-Path $fixture 'build/releases') -Recurse -Filter release.json | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json } | Where-Object sourceCommit -eq $docsSha)
if ($docsPlan.Count -ne 1 -or @($docsPlan[0].components).Count -ne 0) { throw 'Documentation/script-only change scheduled a rebuild.' }
Write-Utf8 (Join-Path $fixture 'dirty.txt') 'uncommitted'
$ErrorActionPreference = 'Continue'
& $runner -NoProfile -File "$scripts/Prepare-Release.ps1" -BaseSha $base *> (Join-Path $fixture 'build/dirty-rejection.log')
if ($LASTEXITCODE -eq 0) { throw 'Dirty checkout was accepted.' }
$ErrorActionPreference = 'Stop'
if (Test-Path -LiteralPath (Join-Path $fake 'remote-invoked')) { throw 'A guarded/default path invoked an external operation.' }
Write-Host "PASS: component selection, default plan without SSH, SHA authorization, unchanged component, APK version/versionCode and dirty-tree guards. Fixture: $fixture"
$global:LASTEXITCODE = 0
