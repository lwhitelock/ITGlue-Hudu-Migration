if (-not (Get-Command -Name Invoke-ITGlueCommandWithRetry -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'Get-ITGluePasswordWithRetry.ps1')
}

function Resolve-ITGlueTenantUrl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ITGlueBaseUrl,
        [Parameter(Mandatory)][securestring]$ITGlueApiKey,
        [AllowNull()][object[]]$Organizations = @()
    )

    try {
        # Reuse the region check's organizations first. Fetch a larger sample
        # only if those records do not expose a usable tenant URL.
        foreach ($sampleSource in @('RegionCheck', 'OrganizationSample')) {
            if ($sampleSource -eq 'OrganizationSample') {
                $apiKey = [pscredential]::new('user', $ITGlueApiKey).GetNetworkCredential().Password
                $response = Invoke-ITGlueCommandWithRetry -OperationName 'IT Glue tenant URL discovery' -RequestGate (Get-ITGluePasswordRequestGate) -Operation {
                    Invoke-WebRequest -Method Get -Uri "$($ITGlueBaseUrl.TrimEnd('/'))/organizations?page[size]=10" `
                        -Headers @{ 'x-api-key' = $apiKey } -ContentType 'application/vnd.api+json' -ErrorAction Stop
                }
                if ([int]$response.StatusCode -lt 200 -or [int]$response.StatusCode -ge 300) { throw "HTTP $($response.StatusCode)" }
                $body = $response.Content | ConvertFrom-Json -AsHashtable -Depth 20 -ErrorAction Stop
                if ($body['errors']) { throw ($body['errors'] | ConvertTo-Json -Depth 20 -Compress) }
                $Organizations = @($body['data'])
            }

            foreach ($organization in $Organizations) {
                if ($null -eq $organization) { continue }
                $attributes = ([pscustomobject]$organization).PSObject.Properties['attributes']
                $sources = @($organization)
                if ($null -ne $attributes) { $sources = @($attributes.Value) + $sources }
                foreach ($source in $sources) {
                    if ($null -eq $source) { continue }
                    foreach ($name in @('resource-url', 'resource_url', 'url')) {
                        $property = ([pscustomobject]$source).PSObject.Properties[$name]
                        if ($null -eq $property) { continue }
                        $uri = $null
                        if ([uri]::TryCreate([string]$property.Value, [UriKind]::Absolute, [ref]$uri) -and
                            $uri.Scheme -eq 'https' -and -not [string]::IsNullOrWhiteSpace($uri.Host) -and
                            [string]::IsNullOrEmpty($uri.UserInfo)) {
                            return [pscustomobject]@{
                                Success = $true
                                Url = $uri.GetLeftPart([UriPartial]::Authority)
                                Message = 'Detected the IT Glue tenant URL from organization records.'
                            }
                        }
                    }
                }
            }
        }
        return [pscustomobject]@{
            Success = $false
            Url = $null
            Message = 'IT Glue authenticated successfully, but the sampled organization records did not provide a tenant URL. Set settings.ITGURL to your IT Glue web app URL.'
        }
    } catch {
        return [pscustomobject]@{
            Success = $false
            Url = $null
            Message = "Could not detect the IT Glue tenant URL. Set settings.ITGURL to your IT Glue web app URL. $($_.Exception.Message)"
        }
    }
}
