#requires -Version 7.5.1
# Offline regression checks: no real credentials or network requests.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
. (Join-Path $repoRoot 'Public/PreFlightTests.ps1')
. (Join-Path $repoRoot 'Public/Resolve-ITGlueApiRegion.ps1')
. (Join-Path $repoRoot 'Public/Resolve-ITGlueTenantUrl.ps1')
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
$script:binaryResponseContent = $true
$script:regionResponseBodies = @{}
$script:organizationData = @()
$script:contactData = @()
$script:contactStatus = 200
$script:locationData = @()
$script:locationStatus = 200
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
    if (([uri]$Uri).AbsolutePath -eq '/contacts') {
        if ($script:contactStatus -ne 200) { throw "HTTP $script:contactStatus" }
        $json = @{data=@($script:contactData)} | ConvertTo-Json -Depth 20 -Compress
    } elseif (([uri]$Uri).AbsolutePath -eq '/locations') {
        if ($script:locationStatus -ne 200) { throw "HTTP $script:locationStatus" }
        $json = @{data=@($script:locationData)} | ConvertTo-Json -Depth 20 -Compress
    } elseif ($script:regionResponseBodies.ContainsKey($origin)) {
        $json = $script:regionResponseBodies[$origin]
    } else {
        $json = if ($script:malformedRegionResponse) { '{"unexpected":true}' } else { @{data=@($script:organizationData)} | ConvertTo-Json -Depth 20 -Compress }
    }
    $content = $json
    if ($script:binaryResponseContent) { $content = [Text.Encoding]::UTF8.GetBytes($json) }
    return @{StatusCode=200;Content=$content}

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
        $script:requests.Clear()
        $result = Resolve-ITGlueApiRegion -ITGlueApiKey $fakeKey
        Assert-Region ($result.Success -and $result.RegionChanged -and $result.BaseUrl -eq $workingRegion) 'An omitted API endpoint was not resolved.'
        Assert-Region ($script:requests.Count -le 3) 'An omitted endpoint exceeded the three regional candidates.'
    }
    $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl '   ' -ITGlueApiKey $fakeKey
    Assert-Region ($result.Success -and $result.BaseUrl -eq $regions[2]) 'A whitespace endpoint was not treated as missing.'
    $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl $null -ITGlueApiKey $fakeKey
    Assert-Region ($result.Success -and $result.BaseUrl -eq $regions[2]) 'A null endpoint was not treated as missing.'
    foreach ($region in $regions) { $script:regionStatuses[$region] = 401 }
    $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl $regions[0] -ITGlueApiKey $fakeKey
    Assert-Region (-not $result.Success -and -not $result.RegionChanged -and $result.BaseUrl -eq $regions[0] -and $result.Attempts.Count -eq 3) 'An invalid key changed the region or skipped a region.'
    Assert-Region ($result.Message -match 'every checked region' -and $result.Message -match 'active') 'An invalid key was reported only as the wrong region.'
    $result = Resolve-ITGlueApiRegion -ITGlueApiKey $fakeKey
    Assert-Region (-not $result.Success -and -not $result.RegionChanged -and $result.Attempts.Count -eq 3 -and [string]::IsNullOrWhiteSpace($result.BaseUrl)) 'An invalid key filled a missing endpoint with an unverified region.'
    foreach ($statusCode in @(403)) {
        $script:regionStatuses[$regions[0]] = $statusCode
        $script:requests.Clear()
        $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl $regions[0] -ITGlueApiKey $fakeKey
        Assert-Region (-not $result.Success -and -not $result.RegionChanged -and $script:requests.Count -eq 1 -and $result.StatusCode -eq $statusCode) 'A nonauthentication failure triggered region switching.'
        $result = Resolve-ITGlueApiRegion -ITGlueApiKey $fakeKey
        Assert-Region (-not $result.Success -and -not $result.RegionChanged -and $result.Attempts.Count -eq 1 -and $result.StatusCode -eq $statusCode) 'A nonauthentication failure filled a missing endpoint with an unverified region.'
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

    $script:malformedRegionResponse = $false
    $script:regionStatuses[$regions[1]] = 200
    foreach ($field in @('resource-url', 'resource_url')) {
        $script:contactData = @(@{id=1;attributes=@{$field='https://tenant.itglue.com/91794/contacts/389362?test=1'}})
        $script:requests.Clear()
        $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey
        Assert-Region ($urlResult.Success -and $urlResult.Url -eq 'https://tenant.itglue.com') "Tenant URL was not extracted from a contact's $field."
        Assert-Region ($script:requests.Count -eq 1 -and $script:requests[0] -like '*/contacts?*size*=10') 'Tenant URL discovery did not read the contacts endpoint.'
        Assert-Region ($urlResult.Message -match 'contact') 'Tenant discovery still claims the URL came from organizations.'
    }
    $script:contactData = @(@{attributes=@{name='No URL'}}, @{attributes=@{'resource-url'='https://custom.example.test:8443/12/contacts/34'}})
    $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey
    Assert-Region ($urlResult.Success -and $urlResult.Url -eq 'https://custom.example.test:8443') 'Contact sampling did not preserve a custom domain and port.'
    $script:contactData = @()
    $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey
    Assert-Region (-not $urlResult.Success -and $urlResult.Message -match 'settings.ITGURL') 'An account without accessible contacts lacked manual URL guidance.'
    foreach ($badUrl in @('not-a-url', 'javascript:alert(1)', 'http://tenant.example.test', 'https://user:password@tenant.example.test')) {
        $script:contactData = @(@{attributes=@{'resource-url'=$badUrl}})
        $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey
        Assert-Region (-not $urlResult.Success -and $null -eq $urlResult.Url) 'An unusable contact resource URL was accepted.'
    }
    $script:contactData = @(@{attributes=@{url='https://customer.example.test';website='https://customer.example.test'}})
    $script:organizationData = @(@{attributes=@{'resource-url'='https://organization.example.test/12'}})
    $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey
    Assert-Region (-not $urlResult.Success) 'Tenant discovery relied on organization data or a contact website.'
    $script:contactStatus = 403
    $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey
    Assert-Region (-not $urlResult.Success -and $urlResult.Message -match 'settings.ITGURL') 'A denied contacts request lacked manual URL guidance.'

    $script:contactStatus = 200
    $script:contactData = @()
    foreach ($field in @('resource-url','resource_url')) {
        $script:locationData = @(@{attributes=@{name='No URL'}}, @{attributes=@{$field='https://fallback.eu.itglue.com/12/locations/34?test=1'}})
        $script:requests.Clear()
        $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey
        Assert-Region ($urlResult.Success -and $urlResult.Url -eq 'https://fallback.eu.itglue.com' -and $urlResult.Message -match 'location') "A location's $field did not supply the fallback tenant URL."
        Assert-Region ($script:requests.Count -eq 2 -and $script:requests[0] -like '*/contacts?*' -and $script:requests[1] -like '*/locations?*size*=10') 'Discovery did not try contacts before locations.'
    }
    $script:contactStatus = 403
    $warnings = @()
    $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey -WarningVariable warnings -WarningAction SilentlyContinue
    Assert-Region ($urlResult.Success -and $warnings.Count -eq 0 -and $urlResult.Message -match 'location') 'A denied contacts request prevented location discovery or emitted an unnecessary warning.'
    $script:contactStatus = 200
    $script:contactData = @(@{attributes=@{'resource-url'='https://preferred.itglue.com/12/contacts/34'}})
    $script:requests.Clear()
    $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey
    Assert-Region ($urlResult.Url -eq 'https://preferred.itglue.com' -and $script:requests.Count -eq 1) 'Locations overrode a usable contact URL or were queried unnecessarily.'
    $script:contactData = @()
    $script:locationData = @(@{attributes=@{url='https://customer.example.test';website='https://customer.example.test'}})
    $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey
    Assert-Region (-not $urlResult.Success -and $urlResult.Message -match 'contact or location') 'An ordinary location website was used as the tenant or the failure omitted the fallback.'
    $script:contactStatus = 403
    $script:locationStatus = 404
    $urlResult = Resolve-ITGlueTenantUrl -ITGlueBaseUrl $regions[1] -ITGlueApiKey $fakeKey
    Assert-Region (-not $urlResult.Success -and $urlResult.Message -match 'contacts:.*403' -and $urlResult.Message -match 'locations:.*404' -and $urlResult.Message -match 'settings.ITGURL') 'Failed discovery did not retain the errors from both endpoints and manual URL guidance.'

    # Real application/vnd.api+json responses can be byte[]; earlier mocks
    # used strings and missed the byte-by-byte JSON parsing failure.
    foreach ($binary in @($true, $false)) {
        $json = '{"data":[{"id":"1","attributes":{"name":"Synthetic café"}}]}'
        $content = $json
        if ($binary) { $content = [Text.Encoding]::UTF8.GetBytes([string][char]0xFEFF + $json) }
        $decoded = ConvertFrom-ITGlueWebResponseJson -Response @{Content=$content} -AsHashtable
        Assert-Region ($decoded -is [Collections.IDictionary] -and $decoded['data'][0]['attributes']['name'] -ceq 'Synthetic café') 'Response decoding lost the JSON object or UTF-8 characters.'
        $decoded = ConvertFrom-ITGlueWebResponseJson -Response @{Content=$content}
        Assert-Region ($decoded.data[0].attributes.name -ceq 'Synthetic café') 'Response decoding changed the default object format.'
        $script:binaryResponseContent = $binary
        $script:regionStatuses[$regions[0]] = 200
        $script:regionStatuses[$regions[1]] = 200
        $script:regionStatuses[$regions[2]] = 200
        $script:regionResponseBodies.Clear()
        $script:regionResponseBodies[$regions[0]] = '{"unexpected":true}'
        $script:requests.Clear()
        $result = Resolve-ITGlueApiRegion -ITGlueApiKey $fakeKey
        Assert-Region ($result.Success -and $result.BaseUrl -eq $regions[1] -and $result.Attempts.Count -eq 2) 'A malformed first region response stopped automatic detection early.'
        Assert-Region ($result.Attempts[0].StatusCode -eq 200 -and $result.Attempts[0].Outcome -eq 'InvalidResponse') 'A malformed response lost its HTTP status or failure type.'
    }
    $script:binaryResponseContent = $true
    foreach ($invalidBody in @('<html>Filtered response</html>', '{"data":"unexpected"}', '[{"data":[]}]', '')) {
        $script:regionResponseBodies[$regions[0]] = $invalidBody
        $result = Resolve-ITGlueApiRegion -ITGlueBaseUrl $regions[0] -ITGlueApiKey $fakeKey
        Assert-Region ($result.Success -and $result.BaseUrl -eq $regions[1]) 'A non-JSON, empty, or unexpected response prevented checking another region.'
    }
    $script:regionResponseBodies.Clear()
    $script:regionStatuses[$regions[0]] = 404
    $result = Resolve-ITGlueApiRegion -ITGlueApiKey $fakeKey
    Assert-Region ($result.Success -and $result.BaseUrl -eq $regions[1]) 'A 404 in the first region stopped discovery early.'
    $script:regionStatuses[$regions[0]] = 200
    $script:malformedRegionResponse = $true
    $result = Resolve-ITGlueApiRegion -ITGlueApiKey $fakeKey
    Assert-Region (-not $result.Success -and $result.Attempts.Count -eq 3 -and $result.FailureReason -eq 'InvalidResponse') 'All-invalid responses did not exhaust the regions or retain the cause.'
    Assert-Region ($result.Message -match 'API region' -and $result.Message -notmatch 'password value access') 'Region validation failure was still labeled as a password-value failure.'
    foreach ($region in $regions) { Assert-Region ($result.Message -match [regex]::Escape($region)) 'Region failure did not identify every attempted endpoint.' }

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
