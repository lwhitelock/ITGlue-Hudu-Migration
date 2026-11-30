. (Join-Path $PSScriptRoot 'Get-ITGluePasswordWithRetry.ps1')

function Resolve-ITGlueApiRegion {
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$ITGlueBaseUrl,
        [Parameter(Mandatory)][securestring]$ITGlueApiKey
    )

    $originalBaseUrl = ([string]$ITGlueBaseUrl).Trim().TrimEnd('/')
    $hasConfiguredRegion = -not [string]::IsNullOrWhiteSpace($originalBaseUrl)
    $regions = @('https://api.itglue.com', 'https://api.eu.itglue.com', 'https://api.au.itglue.com')
    $candidates = if ($hasConfiguredRegion) {
        @($originalBaseUrl) + @($regions | Where-Object { $_ -ne $originalBaseUrl })
    } else { $regions }
    $attempts = [System.Collections.Generic.List[object]]::new()
    $apiKey = [pscredential]::new('user', $ITGlueApiKey).GetNetworkCredential().Password
    if (-not $hasConfiguredRegion) {
        Write-Host 'No IT Glue API region was provided. Detecting the region from your API key...' -ForegroundColor Cyan
    }

    foreach ($candidate in $candidates) {
        $statusCode = $null
        try {
            $response = Invoke-ITGlueCommandWithRetry -OperationName 'IT Glue API region check' -RequestGate (Get-ITGluePasswordRequestGate) -Operation {
                Invoke-WebRequest -Method Get -Uri "$candidate/organizations?page[size]=1" `
                    -Headers @{ 'x-api-key' = $apiKey } -ContentType 'application/vnd.api+json' -ErrorAction Stop
            }
            $statusCode = [int]$response.StatusCode
            if ($statusCode -lt 200 -or $statusCode -ge 300) { throw "HTTP $statusCode" }
            $body = ConvertFrom-ITGlueWebResponseJson -Response $response -AsHashtable
            if ($body -is [System.Collections.IDictionary] -and $body['errors']) {
                throw ($body['errors'] | ConvertTo-Json -Depth 20 -Compress)
            }
            if ($body -isnot [System.Collections.IDictionary] -or -not $body.Contains('data')) {
                throw 'The response did not contain organization data.'
            }
            if ($null -ne $body['data'] -and $body['data'] -isnot [array] -and $body['data'] -isnot [System.Collections.IDictionary]) {
                throw 'The response contained an unexpected organization data format.'
            }
            $attempts.Add([pscustomobject]@{BaseUrl=$candidate;StatusCode=$statusCode;Outcome='Accepted';Message='API key accepted.'})
            return [pscustomobject]@{
                Success = $true
                BaseUrl = $candidate
                RegionChanged = $candidate -ne $originalBaseUrl
                StatusCode = $statusCode
                FailureReason = $null
                Attempts = @($attempts.ToArray())
                Organizations = @($body['data'])
                Message = "IT Glue accepted the API key at $candidate."
            }
        } catch {
            $errorStatus = Get-ITGlueApiExceptionStatusCode -ErrorRecord $_
            if ($null -ne $errorStatus) { $statusCode = $errorStatus }
            $outcome = if ($statusCode -ge 200 -and $statusCode -lt 300) { 'InvalidResponse' } else { 'RequestFailed' }
            $attempts.Add([pscustomobject]@{BaseUrl=$candidate;StatusCode=$statusCode;Outcome=$outcome;Message=$_.Exception.Message})
            # A first-attempt 403 needs IP/permission guidance. Other failures,
            # including malformed or non-JSON responses, do not prove that the
            # remaining regions will fail, so keep checking those candidates.
            if ($attempts.Count -eq 1 -and $statusCode -eq 403) { break }
            if ($hasConfiguredRegion -and $candidate -eq $originalBaseUrl) {
                Write-Host 'Could not validate the configured IT Glue API region. Checking the other IT Glue regions automatically...' -ForegroundColor Yellow
            }
        }
    }

    $failureReason = 'NoRegionValidated'
    $statusCode = $null
    if (@($attempts | Where-Object StatusCode -eq 401).Count -eq $attempts.Count) {
        $statusCode = 401
        $failureReason = 'Unauthorized'
        $message = 'IT Glue rejected this API key in every checked region (North America, Europe, and Australia). Please sign in to the IT Glue web app as an administrator, open Admin > Settings > API Keys, and verify that this key is active, correct, and has not been revoked. Update the migration key and run again. The configured region was not changed; password scope could not be checked.'
    } elseif (@($attempts | Where-Object StatusCode -eq 403).Count -gt 0) {
        $statusCode = 403
        $failureReason = 'Forbidden'
        $forbidden = $attempts | Where-Object StatusCode -eq 403 | Select-Object -First 1
        $message = Get-ITGlueApiAccessFailureMessage -StatusCode 403 -BaseUrl $forbidden.BaseUrl
    } else {
        if (@($attempts | Where-Object Outcome -eq 'InvalidResponse').Count -gt 0) { $failureReason = 'InvalidResponse' }
        $statuses = @($attempts | ForEach-Object { $_.StatusCode } | Select-Object -Unique)
        if ($statuses.Count -eq 1) { $statusCode = $statuses[0] }
        $details = foreach ($attempt in $attempts) {
            $statusText = if ($null -ne $attempt.StatusCode) { "HTTP $($attempt.StatusCode)" } else { 'request error' }
            "$($attempt.BaseUrl): $statusText - $($attempt.Message)"
        }
        $message = 'Could not validate an IT Glue API region after checking the regional endpoints. ' + ($details -join '; ') + ' Verify your API key and any proxy or network filtering. No API endpoint was changed.'
    }
    return [pscustomobject]@{
        Success = $false
        BaseUrl = $originalBaseUrl
        RegionChanged = $false
        StatusCode = $statusCode
        FailureReason = $failureReason
        Attempts = @($attempts.ToArray())
        Message = $message
    }
}
