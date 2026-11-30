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
        try {
            $response = Invoke-ITGlueCommandWithRetry -OperationName 'IT Glue API region check' -RequestGate (Get-ITGluePasswordRequestGate) -Operation {
                Invoke-WebRequest -Method Get -Uri "$candidate/organizations?page[size]=1" `
                    -Headers @{ 'x-api-key' = $apiKey } -ContentType 'application/vnd.api+json' -ErrorAction Stop
            }
            $statusCode = [int]$response.StatusCode
            if ($statusCode -lt 200 -or $statusCode -ge 300) { throw "HTTP $statusCode" }
            $body = $response.Content | ConvertFrom-Json -AsHashtable -Depth 20 -ErrorAction Stop
            if ($body -isnot [System.Collections.IDictionary] -or -not $body.Contains('data')) {
                if ($body -is [System.Collections.IDictionary] -and $body['errors']) {
                    throw ($body['errors'] | ConvertTo-Json -Depth 20 -Compress)
                }
                throw 'IT Glue did not return usable organization data while checking the API region.'
            }
            $attempts.Add([pscustomobject]@{BaseUrl=$candidate;StatusCode=$statusCode})
            return [pscustomobject]@{
                Success = $true
                BaseUrl = $candidate
                RegionChanged = $candidate -ne $originalBaseUrl
                StatusCode = $statusCode
                Attempts = @($attempts.ToArray())
                Organizations = @($body['data'])
                Message = "IT Glue accepted the API key at $candidate."
            }
        } catch {
            $statusCode = Get-ITGlueApiExceptionStatusCode -ErrorRecord $_
            $attempts.Add([pscustomobject]@{BaseUrl=$candidate;StatusCode=$statusCode})
            $message = Get-ITGlueApiAccessFailureMessage -StatusCode $statusCode -BaseUrl $candidate -ErrorMessage $_.Exception.Message
            # Only a 401 from the first endpoint triggers attempts elsewhere.
            # A 403 there needs IP/permission guidance.
            if ($attempts.Count -eq 1 -and $statusCode -ne 401) { break }
            if ($hasConfiguredRegion -and $candidate -eq $originalBaseUrl) {
                Write-Host 'IT Glue returned 401 in the configured region. You may have supplied an incorrect region. Checking the other IT Glue regions automatically...' -ForegroundColor Yellow
            }
        }
    }

    if (@($attempts | Where-Object StatusCode -eq 401).Count -eq $attempts.Count) {
        $statusCode = 401
        $message = 'IT Glue rejected this API key in every checked region (North America, Europe, and Australia). Please sign in to the IT Glue web app as an administrator, open Admin > Settings > API Keys, and verify that this key is active, correct, and has not been revoked. Update the migration key and run again. The configured region was not changed; password scope could not be checked.'
    } elseif (@($attempts | Where-Object StatusCode -eq 403).Count -gt 0) {
        $statusCode = 403
        $forbidden = $attempts | Where-Object StatusCode -eq 403 | Select-Object -First 1
        $message = Get-ITGlueApiAccessFailureMessage -StatusCode 403 -BaseUrl $forbidden.BaseUrl
    }
    return [pscustomobject]@{
        Success = $false
        BaseUrl = $originalBaseUrl
        RegionChanged = $false
        StatusCode = $statusCode
        Attempts = @($attempts.ToArray())
        Message = $message
    }
}
