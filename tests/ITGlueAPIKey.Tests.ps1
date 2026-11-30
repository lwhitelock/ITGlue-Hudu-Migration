#requires -Version 7.5.1
# Offline checks with synthetic credentials only.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
. (Join-Path $repoRoot 'Public/Normalize-ITGlueAPIKey.ps1')
$checks = 0
function Assert-APIKey {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:checks++
}

$key = 'ITG.' + ('0123456789abcdef' * 2) + '.' + ('Az0_-' * 12) + 'Wxyz'
$warnings = @()
$result = Normalize-ITGlueAPIKey -ApiKey $key -WarningVariable warnings
Assert-APIKey ($result -ceq $key -and $result.Length -eq 101) 'A clean key changed case, punctuation, or length.'
Assert-APIKey (@($warnings).Count -eq 0) 'A clean key generated a warning.'

foreach ($artifact in @(" ", "`t", "`r`n", [string][char]0x00A0, [string][char]0x200B, [string][char]0x200E, [string][char]0x2060, [string][char]0xFEFF, [string][char]0, '"', "'", [string][char]0x201C, [string][char]0x201D, '\', '!')) {
    # Include artifacts inside the key as well as at its edges.
    $pasted = $artifact + $key.Substring(0, 45) + $artifact + $key.Substring(45) + $artifact
    $warnings = @()
    $result = Normalize-ITGlueAPIKey -ApiKey $pasted -WarningVariable warnings -WarningAction SilentlyContinue
    Assert-APIKey ($result -ceq $key) 'A copy/paste artifact survived cleanup or changed the credential.'
    Assert-APIKey (@($warnings).Count -eq 1 -and [string]$warnings[0] -ceq "Removed $($artifact.Length * 3) unexpected character(s) from the IT Glue API key.") 'Cleanup did not report only the removal count.'
}

Assert-APIKey ((Normalize-ITGlueAPIKey -ApiKey $null) -ceq '') 'Null input did not remain empty.'
Assert-APIKey ((Normalize-ITGlueAPIKey -ApiKey '') -ceq '') 'Empty input did not remain empty.'
Assert-APIKey ((Normalize-ITGlueAPIKey -ApiKey " `t$([char]0x200B)" -WarningAction SilentlyContinue) -ceq '') 'Artifact-only input became a credential.'
$warnings = @()
$result = Normalize-ITGlueAPIKey -ApiKey $result -WarningVariable warnings
Assert-APIKey ($result -ceq $key -and @($warnings).Count -eq 0) 'Repeated cleanup changed the key or warned again.'

Write-Output "Passed $checks IT Glue API key cleanup checks (offline; synthetic credentials)."
