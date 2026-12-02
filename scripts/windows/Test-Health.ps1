[CmdletBinding()]
param([ValidateSet('Official','Local')][string]$Target = 'Official')
. "$PSScriptRoot/Common.ps1"
$urls = if ($Target -eq 'Official') {
    @('https://api.tatuzin.com.br/api/readiness','https://painel.tatuzin.com.br','https://admin.tatuzin.com.br')
} else { @('http://127.0.0.1:4000/api/readiness') }
foreach ($url in $urls) {
    $response = Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec 20
    if ($response.StatusCode -ne 200) { throw "Health failed: $url" }
    if ($url.EndsWith('/readiness')) {
        $body = $response.Content | ConvertFrom-Json
        if ($body.ready -ne $true) { throw "Readiness payload is not healthy: $url" }
    }
    Write-Host "HTTP 200 $url"
}
