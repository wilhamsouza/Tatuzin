[CmdletBinding()]
param([Parameter(Mandatory)][string]$ArtifactDirectory,[string]$SshAlias='tatu-vm',[switch]$Execute,[string]$AuthorizationSha)
. "$PSScriptRoot/Enter-Environment.ps1"
Assert-SshAlias $SshAlias
$folder = (Resolve-Path -LiteralPath $ArtifactDirectory).Path
$metadata = Get-Content (Join-Path $folder 'apk.json') -Raw | ConvertFrom-Json
Assert-CleanCommit $metadata.sourceCommit
if ($metadata.package -ne 'br.com.tatuzin.gestao.pilot2' -or $metadata.api -ne 'https://api.tatuzin.com.br/api' -or $metadata.signing -ne 'unsigned') { throw 'Invalid official pilot candidate.' }
$apk = Join-Path $folder 'pilot-unsigned.apk'
if ((Get-FileHash $apk -Algorithm SHA256).Hash -ne $metadata.sha256) { throw 'APK hash mismatch.' }
Invoke-Native (Join-Path $env:ANDROID_HOME 'build-tools/35.0.0/zipalign.exe') @('-c','-P','16','4',$apk)
if ($metadata.sourceCommit -notmatch '^[a-f0-9]{40}$' -or $metadata.sha256 -notmatch '^[a-f0-9]{64}$') { throw 'Invalid candidate identity.' }
$id = "apk-$($metadata.sourceCommit.Substring(0,12))-$($metadata.sha256.Substring(0,12))"
$remote = "/home/ubuntu/tatuzin-private-releases/$id"
Write-Host "PLAN: transfer unsigned APK and metadata to $SshAlias ($id); sign separately on the VM."
if (!$Execute) { return }
if ($AuthorizationSha -cne $metadata.sourceCommit) { throw 'Transfer needs explicit SHA authorization.' }
& "$PSScriptRoot/Test-GitHubChecks.ps1" -Sha $metadata.sourceCommit
Invoke-Native ssh @('-o','BatchMode=yes',$SshAlias,"umask 077; mkdir '$remote'")
Invoke-Native scp @($apk,(Join-Path $folder 'apk.json'),(Join-Path $folder 'SHA256SUMS'),"${SshAlias}:$remote/")
Invoke-Native ssh @('-o','BatchMode=yes',$SshAlias,"cd '$remote' && sha256sum --check SHA256SUMS")
Write-Host "Transfer verified. Follow docs/DEPLOYMENT.md to sign and verify the update; staging: $remote"
