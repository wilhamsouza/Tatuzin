# Windows PowerShell 5.1 and PowerShell 7; dot-source from the entry points.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:RepoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))

function Invoke-Native {
    param([string]$File)
    # Simple function + explicit flattening also works on Windows PowerShell 5.1,
    # whose ValueFromRemainingArguments joins a supplied array into one argument.
    $nativeArguments = @($args | ForEach-Object { $_ })
    & $File @nativeArguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$File failed (exit $LASTEXITCODE)." }
}
function Get-Git {
    $gitArguments = @($args | ForEach-Object { $_ })
    $result = & git -C $script:RepoRoot @gitArguments
    if ($LASTEXITCODE -ne 0) { throw 'Git failed.' }
    return $result
}
function Assert-CleanCommit {
    param([string]$Sha)
    if ($Sha -notmatch '^[a-f0-9]{40}$') { throw 'Use the full lowercase commit SHA.' }
    if ((Get-Git @('rev-parse', 'HEAD')) -ne $Sha) { throw 'HEAD differs from release SHA.' }
    if (Get-Git @('status', '--porcelain')) { throw 'Commit/review local changes first.' }
}
function Write-Utf8 {
    param([string]$Path, [string]$Value)
    [IO.File]::WriteAllText($Path, $Value.Replace("`r`n", "`n"), (New-Object Text.UTF8Encoding $false))
}
function Assert-SshAlias {
    param([string]$Alias)
    if ($Alias -notmatch '^[a-zA-Z][a-zA-Z0-9_-]{0,63}$') { throw 'Use a configured SSH alias, without shell characters.' }
}
