[CmdletBinding()]
param([Parameter(Mandatory)][ValidatePattern('^erp-\d{8}T\d{6}Z-[a-f0-9]{12}$')][string]$ReleaseId,[Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$ReleaseSha,[Parameter(Mandatory)][ValidateSet('backend','owner','admin')][string[]]$Component,[string]$SshAlias='tatu-vm',[switch]$Execute,[string]$AuthorizationSha)
. "$PSScriptRoot/Enter-Environment.ps1"
Assert-SshAlias $SshAlias
$remote = "/home/ubuntu/tatuzin-private-releases/$ReleaseId"
Write-Host "PLAN: restore saved application image/links for $($Component -join ',') from $ReleaseId. Database migrations remain."
if (!$Execute) { return }
if ($AuthorizationSha -cne $ReleaseSha) { throw 'Rollback needs explicit authorization for the release being reverted.' }
Invoke-Native ssh @('-o','BatchMode=yes',$SshAlias,"bash '$remote/incoming/deploy-erp.sh' rollback '$remote' '$ReleaseSha' '$($Component -join ',')' no")
& "$PSScriptRoot/Test-Health.ps1"
