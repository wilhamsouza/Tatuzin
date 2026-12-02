[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Manifest,
    [Parameter(Mandatory)][ValidateSet('backend','owner','admin')][string[]]$Component,
    [string]$SshAlias = 'tatu-vm', [switch]$Execute,
    [string]$AuthorizationSha, [switch]$AllowMigrations
)
. "$PSScriptRoot/Enter-Environment.ps1"
Assert-SshAlias $SshAlias
$file = (Resolve-Path -LiteralPath $Manifest).Path
$release = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
$sha = $release.sourceCommit
Assert-CleanCommit $sha
if ($release.releaseId -notmatch '^erp-\d{8}T\d{6}Z-[a-f0-9]{12}$' -or $release.baseCommit -notmatch '^[a-f0-9]{40}$') { throw 'Invalid release manifest.' }
foreach ($item in $Component) {
    if ($item -notin $release.components) { throw "Unchanged component: $item" }
    if ($item -ne 'backend') {
        $artifact = @($release.artifacts | Where-Object name -eq "$item.tar.gz")
        if ($artifact.Count -ne 1) { throw "Prepare the $item web artifact with -BuildWeb." }
        $hash = (Get-FileHash (Join-Path (Split-Path $file) $artifact[0].name) -Algorithm SHA256).Hash
        if ($hash -ne $artifact[0].sha256) { throw 'Artifact hash mismatch.' }
    }
}
Write-Host "PLAN: $($Component -join ',') at $sha; base $($release.baseCommit); migrations $($release.migrations)."
if (!$Execute) { Write-Host 'No SSH transfer/deploy. Apply only with -Execute -AuthorizationSha <approved SHA>.'; return }
if ($AuthorizationSha -cne $sha) { throw 'Explicit authorization must identify this exact release SHA.' }
if ($release.migrations -and 'backend' -in $Component -and !$AllowMigrations) { throw 'Migration changes require -AllowMigrations after review.' }
& "$PSScriptRoot/Test-GitHubChecks.ps1" -Sha $sha
$remote = "/home/ubuntu/tatuzin-private-releases/$($release.releaseId)"
Invoke-Native ssh @('-o','BatchMode=yes',$SshAlias,"umask 077; mkdir -p '$remote/incoming'")
Invoke-Native scp @($file,"${SshAlias}:$remote/incoming/release.json")
Invoke-Native scp @((Join-Path $script:RepoRoot 'backend/scripts/deploy-erp.sh'),(Join-Path $script:RepoRoot 'backend/scripts/stage-web-release.py'),"${SshAlias}:$remote/incoming/")
foreach ($item in $Component) {
    if ($item -ne 'backend') { Invoke-Native scp @((Join-Path (Split-Path $file) "$item.tar.gz"),"${SshAlias}:$remote/incoming/") }
}
$migration = if ($AllowMigrations) { 'yes' } else { 'no' }
Invoke-Native ssh @('-o','BatchMode=yes',$SshAlias,"bash '$remote/incoming/deploy-erp.sh' apply '$remote' '$sha' '$($Component -join ',')' '$migration'")
& "$PSScriptRoot/Test-Health.ps1"
