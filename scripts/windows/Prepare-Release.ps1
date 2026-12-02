[CmdletBinding()]
param([Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$BaseSha, [switch]$BuildWeb)
. "$PSScriptRoot/Enter-Environment.ps1"
$sha = (Get-Git @('rev-parse','HEAD')).Trim()
Assert-CleanCommit $sha
Get-Git @('merge-base','--is-ancestor',$BaseSha,$sha) | Out-Null
$changed = @(Get-Git @('diff','--name-only',$BaseSha,$sha))
$runtimeChanged = @($changed | Where-Object { $_ -notmatch '\.test\.ts$' })
$components = @()
if ($runtimeChanged -match '^backend/(src/|prisma/|package(-lock)?\.json$|tsconfig\.json$|Dockerfile$|docker-entrypoint\.sh$)') { $components += 'backend' }
if ($changed -match '^(owner_web|packages/tatuzin_design_system)/(lib/|web/|assets/|pubspec\.(yaml|lock)$)') { $components += 'owner' }
if ($changed -match '^(admin_web|packages/tatuzin_design_system)/(lib/|web/|assets/|pubspec\.(yaml|lock)$)') { $components += 'admin' }
if ($changed -match '^(lib/|android/|pubspec\.(yaml|lock)$|assets/|packages/tatuzin_design_system/(lib/|assets/|pubspec\.(yaml|lock)$))') { $components += 'app' }
$manual = @($changed | Where-Object { $_ -match '^backend/.*compose.*\.ya?ml$|^\.flutter-version$|^\.node-version$|^config/' })
if ($manual.Count) { throw "Runtime/Compose changes require a separately reviewed plan: $($manual -join ', ')" }
$id = 'erp-' + [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ') + '-' + $sha.Substring(0,12)
$out = Join-Path $script:RepoRoot "build/releases/$id"
New-Item -ItemType Directory -Path $out | Out-Null
$artifacts = @()
foreach ($web in @('owner','admin')) {
    if (!$BuildWeb -or $web -notin $components) { continue }
    $folder = Join-Path $script:RepoRoot "${web}_web"
    Push-Location $folder
    try {
        Invoke-Native flutter @('build','web','--release','--no-pub',"--dart-define=TATUZIN_$($web.ToUpperInvariant())_API_URL=https://api.tatuzin.com.br/api")
        Assert-CleanCommit $sha
        $webRoot = Join-Path $folder 'build/web'
        Write-Utf8 (Join-Path $webRoot 'release.json') ([ordered]@{sourceCommit=$sha;release="$web-$id";createdUtc=[DateTime]::UtcNow.ToString('o');mainDartJsSha256=(Get-FileHash (Join-Path $webRoot 'main.dart.js') -Algorithm SHA256).Hash.ToLowerInvariant()} | ConvertTo-Json)
        $name = "$web.tar.gz"
        Invoke-Native tar.exe @('-czf',(Join-Path $out $name),'-C',$webRoot,'.')
        $artifacts += @{name=$name;sha256=(Get-FileHash (Join-Path $out $name) -Algorithm SHA256).Hash.ToLowerInvariant()}
    } finally { Pop-Location }
}
$manifest = [ordered]@{schemaVersion=1;releaseId=$id;sourceCommit=$sha;baseCommit=$BaseSha;components=@($components);migrations=[bool]($changed -match '^backend/prisma/migrations/');artifacts=@($artifacts);changedFiles=$changed;createdUtc=[DateTime]::UtcNow.ToString('o')}
Write-Utf8 (Join-Path $out 'release.json') ($manifest | ConvertTo-Json -Depth 6)
Write-Host "Release plan: $out/release.json; changed components: $($components -join ', ')."
