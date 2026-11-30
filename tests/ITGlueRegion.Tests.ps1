#requires -Version 7.5.1
# Offline regression checks: no real credentials or network requests.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
. (Join-Path $repoRoot 'Public/PreFlightTests.ps1')
. (Join-Path $repoRoot 'Public/Resolve-ITGlueApiRegion.ps1')
$checks = 0
function Assert-Region {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:checks++
}

$script:ITGluePasswordRequestGate = New-ITGluePasswordRequestGate -MinimumIntervalMilliseconds 0
$fakeKey = ConvertTo-SecureString 'synthetic-api-key' -AsPlainText -Force
$script:requests = [System.Collections.Generic.List[string]]::new()
$script:passwordFailure = ''
$script:passwordAttributes = [pscustomobject]@{name='Synthetic record'}
$script:regionStatuses = @{}
$script:malformedRegionResponse = $false
function Get-ITGlueBaseURI { return 'https://api.eu.itglue.com' }
function Get-ITGlueAPIKey { return $fakeKey }
function Get-ITGluePasswords {
    # The real module permits show_password only for a single-record request.
    [CmdletBinding(DefaultParameterSetName='index')]
    param(
        [Parameter(ParameterSetName='show')]$id,
        [Parameter(ParameterSetName='index')]$page_size,
        [Parameter(ParameterSetName='show')][bool]$show_password = $true
    )
    $script:requests.Add("module:$id")
    if ($script:passwordFailure -eq 'HttpException401') {
        $response = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::Unauthorized)
        throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: 401 (Unauthorized).', $response)
    }
    if ($script:passwordFailure) { Write-Error $script:passwordFailure; return }
    $record = [pscustomobject]@{id=42;attributes=$script:passwordAttributes}
    if ($id) { return [pscustomobject]@{data=$record} }
    return [pscustomobject]@{data=@($record)}
}
function Invoke-WebRequest {
    [CmdletBinding()]
    param($Method, $Uri, $Headers, $ContentType)
    $script:requests.Add([string]$Uri)
    Assert-Region ($Headers['x-api-key'] -ceq 'synthetic-api-key') 'A region check did not use the supplied credential.'
    $origin = ([uri]$Uri).GetLeftPart([UriPartial]::Authority)
    if (-not $script:regionStatuses.ContainsKey($origin)) { throw "Unexpected endpoint: $origin" }
    $statusCode = $script:regionStatuses[$origin]
    if ($statusCode -ne 200) { throw "HTTP $statusCode" }
    return @{StatusCode=200;Content=$(if ($script:malformedRegionResponse) { '{"unexpected":true}' } else { '{"data":[]}' })}
}

try {
    foreach ($failure in @('HttpException401', 'Response status code does not indicate success: 401 (Unauthorized).', '{"errors":[{"status":"401","title":"Bad credentials"}]}')) {
        $script:passwordFailure = $failure
        $result = Test-ITGlueAPIKeyPasswordScope -Detailed -WarningAction SilentlyContinue
        Assert-Region (-not $result.Success -and -not $result.Determined -and $result.StatusCode -eq 401) 'An authentication failure was reported as a determined scope failure.'
        Assert-Region ($result.Message -match 'incorrect IT Glue API region' -and $result.Message -match 'settings.ITGAPIEndpoint') '401 did not identify the region setting to correct.'
        Assert-Region ($result.Message -match 'paused, invalid, or revoked') '401 incorrectly guaranteed that the API key was valid.'
    }
    $script:passwordFailure = 'Forbidden'
    $result = Test-ITGlueAPIKeyPasswordScope -Detailed -WarningAction SilentlyContinue
    Assert-Region ($result.StatusCode -eq 403 -and $result.Message -match 'IP Access Control') 'A bare Forbidden error lost IP access guidance.'
    $script:passwordFailure = ''
    $missingScope = Test-ITGlueAPIKeyPasswordScope -Detailed -WarningAction SilentlyContinue
    Assert-Region (-not $missingScope.Success -and $missingScope.Determined -and $missingScope.Message -ceq 'IT Glue returned the password record, but not the password value. This usually means the API key can list password metadata but does not have Password Access enabled.') 'The existing missing-scope message changed.'
    $script:passwordAttributes = [pscustomobject]@{password='synthetic-secret'}
    $result = Test-ITGlueAPIKeyPasswordScope -Detailed -WarningAction SilentlyContinue
    Assert-Region ($result.Success -and $result.Determined) 'A readable password failed preflight.'
    Assert-Region ($result.Message -notmatch 'synthetic-secret') 'A diagnostic exposed a password.'

    $regions = @('https://api.itglue.com', 'https://api.eu.itglue.com', 'https://api.au.itglue.com')
    foreach ($workingRegion in $regions) {
        foreach ($region in $regions) { $script:regionStatuses[$region] = $(if ($region -eq $workingRegion) { 200 } else { 401 }) }
        $script:requests.Clear()
        $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl $regions[0] -ITGlueApiKey $fakeKey
        Assert-Region ($result.Success -and $result.BaseUrl -eq $workingRegion -and $result.RegionChanged -eq ($workingRegion -ne $regions[0])) 'Region detection did not select the endpoint that accepted the key.'
        Assert-Region ($script:requests.Count -le 3 -and @($script:requests | Select-Object -Unique).Count -eq $script:requests.Count) 'Region detection made duplicate attempts or exceeded three regions.'
        if ($workingRegion -eq $regions[0]) { Assert-Region ($script:requests.Count -eq 1) 'A working configured region triggered extra attempts.' }
    }
    foreach ($region in $regions) { $script:regionStatuses[$region] = 401 }
    $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl $regions[0] -ITGlueApiKey $fakeKey
    Assert-Region (-not $result.Success -and -not $result.RegionChanged -and $result.BaseUrl -eq $regions[0] -and $result.Attempts.Count -eq 3) 'An invalid key changed the region or skipped a region.'
    Assert-Region ($result.Message -match 'every checked region' -and $result.Message -match 'active') 'An invalid key was reported only as the wrong region.'
    foreach ($statusCode in @(403, 404)) {
        $script:regionStatuses[$regions[0]] = $statusCode
        $script:requests.Clear()
        $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl $regions[0] -ITGlueApiKey $fakeKey
        Assert-Region (-not $result.Success -and -not $result.RegionChanged -and $script:requests.Count -eq 1 -and $result.StatusCode -eq $statusCode) 'A nonauthentication failure triggered region switching.'
    }
    $script:regionStatuses[$regions[0]] = 401
    $script:regionStatuses[$regions[1]] = 403
    $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl $regions[0] -ITGlueApiKey $fakeKey
    Assert-Region (-not $result.Success -and $result.Message -match [regex]::Escape($regions[1])) 'A forbidden alternate endpoint was attributed to the wrong region.'
    $script:regionStatuses[$regions[2]] = 200
    $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl $regions[0] -ITGlueApiKey $fakeKey
    Assert-Region ($result.Success -and $result.BaseUrl -eq $regions[2]) 'An alternate region failure prevented finding a working region.'
    $script:regionStatuses[$regions[0]] = 200
    $script:malformedRegionResponse = $true
    $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl $regions[0] -ITGlueApiKey $fakeKey
    Assert-Region (-not $result.Success -and -not $result.RegionChanged) 'Malformed organization data was accepted as a working region.'

    # Execute the actual migration failure summary, stopping before its exit.
    $tokens=$null; $parseErrors=$null
    $mainAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $repoRoot 'ITGlue-Hudu-Migration.ps1'), [ref]$tokens, [ref]$parseErrors)
    $summary = $mainAst.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.IfStatementAst] -and $_.Extent.Text -match 'One or both of your API keys' }
    $summaryCode = [scriptblock]::Create($summary.Extent.Text)
    $script:messages = [System.Collections.Generic.List[string]]::new()
    function Write-Host { param($Object, $ForegroundColor) $script:messages.Add([string]$Object) }
    function Stop-ITGlueExportBootstrapJobIfRunning { throw 'Stopped before exit.' }
    $itglueScopeOk=$false; $huduScopeOk=$true
    foreach ($determined in @($false, $true)) {
        $itglueScopeCheck = [pscustomobject]@{Determined=$determined}
        $script:messages.Clear()
        try { & $summaryCode } catch { if ($_.Exception.Message -ne 'Stopped before exit.') { throw } }
        if ($determined) { Assert-Region ($script:messages[0] -match 'required scope') 'The known missing-scope summary changed.' }
        else { Assert-Region ($script:messages[0] -match 'API access could not be verified' -and $script:messages[0] -notmatch 'required scope') 'The migration still mislabeled an authentication failure as missing scope.' }
    }
    Write-Output "Passed $checks IT Glue region and diagnostic checks (offline)."
} finally {
    Remove-Item -LiteralPath $script:ITGluePasswordRequestGate.StatePath -Force -ErrorAction SilentlyContinue
}
