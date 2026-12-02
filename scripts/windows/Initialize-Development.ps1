[CmdletBinding()]
param()
. "$PSScriptRoot/Enter-Environment.ps1"
$envFile = Join-Path $script:RepoRoot 'backend/.env'
if (!(Test-Path -LiteralPath $envFile)) {
    $password = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'build/postgres-local/password') -Raw).Trim()
    $bytes = New-Object byte[] 48
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $jwt = [BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant()
    $example = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'backend/.env.example') -Raw
    Write-Utf8 $envFile ($example.Replace('REPLACE_LOCAL_DB_PASSWORD',$password).Replace('REPLACE_LOCAL_JWT_SECRET',$jwt))
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    Invoke-Native icacls.exe @($envFile,'/inheritance:r','/grant:r',"*${sid}:F")
    Write-Host 'Created private backend/.env for the isolated local development database.'
} else { Write-Host 'Preserved existing backend/.env.' }
$defines = Join-Path $script:RepoRoot 'config/development.json'
if (!(Test-Path -LiteralPath $defines)) { Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'config/development.example.json') -Destination $defines }
