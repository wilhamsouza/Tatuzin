[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('backend','app','owner','admin')][string[]]$Component)
. "$PSScriptRoot/Enter-Environment.ps1"
foreach ($item in $Component) {
    $folder = @{backend='backend';app='.';owner='owner_web';admin='admin_web'}[$item]
    Push-Location (Join-Path $script:RepoRoot $folder)
    try {
        if ($item -eq 'backend') {
            Invoke-Native npm.cmd @('ci')
            Invoke-Native npm.cmd @('run','prisma:generate')
        } else { Invoke-Native flutter @('pub','get','--enforce-lockfile') }
    } finally { Pop-Location }
}
