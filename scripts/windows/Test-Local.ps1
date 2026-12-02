[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('backend','app','owner','admin')][string]$Component,
    [string[]]$Path = @(), [switch]$Integration
)
. "$PSScriptRoot/Enter-Environment.ps1"
$folder = @{backend='backend';app='.';owner='owner_web';admin='admin_web'}[$Component]
$names = @('DATABASE_URL','INTEGRATION_TEST_DATABASE_URL','JWT_SECRET','NODE_ENV','APP_ENV','RUN_INTEGRATION_TESTS','TATUZIN_RUN_CROSS_STACK')
$saved = @{}
foreach ($name in $names) { $saved[$name] = [Environment]::GetEnvironmentVariable($name,'Process') }
Push-Location (Join-Path $script:RepoRoot $folder)
try {
    if ($Component -eq 'backend') {
        # Never inherit .env.production or a caller's database. Only our own local cluster.
        $dbRoot = Join-Path $script:RepoRoot 'build/postgres-local'
        Invoke-Native pg_ctl @('status','-D',(Join-Path $dbRoot 'data'))
        $password = (Get-Content -LiteralPath (Join-Path $dbRoot 'password') -Raw).Trim()
        $env:DATABASE_URL = "postgresql://tatuzin_local:${password}@127.0.0.1:55442/tatuzin_cash_test"
        $env:INTEGRATION_TEST_DATABASE_URL = "postgresql://tatuzin_local:${password}@127.0.0.1:55442/tatuzin_integration_test"
        $env:JWT_SECRET = 'isolated-local-test-secret-only-123456'
        $env:APP_ENV = 'ci'; $env:NODE_ENV = 'test'; $env:RUN_INTEGRATION_TESTS = 'false'; $env:TATUZIN_RUN_CROSS_STACK = 'false'
        Invoke-Native npm.cmd @('run','prisma:deploy')
        Invoke-Native npm.cmd @('run','build')
        if ($Integration) {
            $env:RUN_INTEGRATION_TESTS = 'true'
            Invoke-Native npm.cmd @('run','prisma:migrate:integration')
            Invoke-Native npm.cmd @('run','test:integration')
        } elseif ($Path.Count) { Invoke-Native node (@('--import','tsx','--test','--test-concurrency=1') + $Path) }
        else { Invoke-Native npm.cmd @('test') }
    } else {
        if ($Integration) { throw 'Integration switch is for backend only.' }
        Invoke-Native flutter @('analyze','--no-pub')
        Invoke-Native flutter (@('test','--no-pub','--concurrency=1') + $Path)
    }
} finally {
    Pop-Location
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name,$saved[$name],'Process') }
}
