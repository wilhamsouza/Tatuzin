[CmdletBinding()]
param([Parameter(Mandatory)][string]$Manifest,[Parameter(Mandatory)][ValidateSet('owner','admin')][string[]]$Component,[string]$SshAlias='tatu-vm',[switch]$Execute,[string]$AuthorizationSha)
& "$PSScriptRoot/Publish-Release.ps1" -Manifest $Manifest -Component $Component -SshAlias $SshAlias -Execute:$Execute -AuthorizationSha $AuthorizationSha
