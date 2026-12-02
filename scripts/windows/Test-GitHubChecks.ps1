[CmdletBinding()]
param([Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$Sha)
. "$PSScriptRoot/Enter-Environment.ps1"
$runs = & gh run list --repo wilhamsouza/Tatuzin --commit $Sha --limit 30 --json workflowName,status,conclusion,headSha,url | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw 'Cannot read GitHub Actions checks.' }
foreach ($workflow in @('CI','Experience pilot APK')) {
    $latest = @($runs | Where-Object { $_.workflowName -eq $workflow -and $_.headSha -eq $Sha }) | Select-Object -First 1
    if (!$latest -or $latest.status -ne 'completed' -or $latest.conclusion -ne 'success') { throw "Latest $workflow run for this exact SHA is absent, pending or unsuccessful." }
    Write-Host "$workflow successful: $($latest.url)"
}
