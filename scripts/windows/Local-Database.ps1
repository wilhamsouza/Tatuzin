[CmdletBinding()]
param([ValidateSet('Initialize','Start','Stop','Status')][string]$Action = 'Status')
. "$PSScriptRoot/Enter-Environment.ps1"
$dbRoot = Join-Path $script:RepoRoot 'build/postgres-local'
$data = Join-Path $dbRoot 'data'
$passwordFile = Join-Path $dbRoot 'password'
$pg = Join-Path $script:WindowsSettings.PostgresRoot 'bin'
if ((& "$pg/pg_ctl.exe" --version) -notmatch '16\.') { throw 'Use PostgreSQL 16 binaries.' }
if ($Action -eq 'Initialize') {
    if (Test-Path -LiteralPath $data) { throw 'Data directory exists; use Start. It will never be reset.' }
    if (Test-NetConnection 127.0.0.1 -Port 55442 -InformationLevel Quiet -WarningAction SilentlyContinue) { throw 'Port 55442 already in use; refusing to reuse an unknown server.' }
    New-Item -ItemType Directory -Force $dbRoot | Out-Null
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    Write-Utf8 $passwordFile ([BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant())
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    Invoke-Native icacls.exe @($dbRoot,'/inheritance:r','/grant:r',"*${sid}:(OI)(CI)F")
    Invoke-Native "$pg/initdb.exe" @('-D',$data,'-U','tatuzin_local',"--pwfile=$passwordFile",'--auth-host=scram-sha-256','--auth-local=scram-sha-256','--encoding=UTF8','--locale=C')
    Add-Content -LiteralPath (Join-Path $data 'postgresql.conf') -Value "`nlisten_addresses = '127.0.0.1'`nport = 55442`nshared_buffers = '64MB'`nmax_connections = 20"
}
if (!(Test-Path -LiteralPath (Join-Path $data 'PG_VERSION'))) { throw 'Initialize the isolated cluster first.' }
if ((Get-Content (Join-Path $data 'PG_VERSION')).Trim() -ne '16') { throw 'Unexpected data version.' }
switch ($Action) {
    { $_ -in 'Initialize','Start' } {
        & "$pg/pg_ctl.exe" status -D $data | Out-Host
        if ($LASTEXITCODE -ne 0) {
            # No pipeline handles inherited by postgres; wait for pg_ctl, not its server tree.
            $startArgs = @('start','-D',('"{0}"' -f $data),'-l',('"{0}"' -f (Join-Path $dbRoot 'server.log')),'-w')
            $process = Start-Process -FilePath "$pg/pg_ctl.exe" -ArgumentList $startArgs -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $dbRoot 'start.stdout.log') -RedirectStandardError (Join-Path $dbRoot 'start.stderr.log')
            if (!$process.WaitForExit(30000) -or $process.ExitCode -ne 0) { throw 'Cluster start failed; inspect build/postgres-local/start.*.log.' }
        }
        # Retry-safe provisioning on our own cluster; never delete/reset existing databases.
        if ($Action -in 'Initialize','Start') {
            $oldPassword = $env:PGPASSWORD
            try {
                $env:PGPASSWORD = (Get-Content -LiteralPath $passwordFile -Raw).Trim()
                foreach ($name in @('tatuzin_dev','tatuzin_cash_test','tatuzin_integration_test')) {
                    $exists = & "$pg/psql.exe" -w -h 127.0.0.1 -p 55442 -U tatuzin_local -d postgres -Atc "SELECT 1 FROM pg_database WHERE datname='$name'"
                    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect own local cluster.' }
                    if ($exists -ne '1') { Invoke-Native "$pg/createdb.exe" @('-w','-h','127.0.0.1','-p','55442','-U','tatuzin_local',$name) }
                }
            } finally { $env:PGPASSWORD = $oldPassword }
        }
    }
    'Stop' { Invoke-Native "$pg/pg_ctl.exe" @('stop','-D',$data,'-m','fast','-w') }
    'Status' { Invoke-Native "$pg/pg_ctl.exe" @('status','-D',$data) }
}
