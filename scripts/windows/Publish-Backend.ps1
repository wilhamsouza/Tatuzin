[CmdletBinding()]
param([Parameter(Mandatory)][string]$Manifest,[string]$SshAlias='tatu-vm',[switch]$Execute,[string]$AuthorizationSha,[switch]$AllowMigrations)
& "$PSScriptRoot/Publish-Release.ps1" -Manifest $Manifest -Component backend -SshAlias $SshAlias -Execute:$Execute -AuthorizationSha $AuthorizationSha -AllowMigrations:$AllowMigrations
