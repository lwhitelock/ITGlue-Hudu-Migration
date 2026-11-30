if (-not (Get-Command -Name Invoke-ITGlueCommandWithRetry -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'Get-ITGluePasswordWithRetry.ps1')
}

function Resolve-ITGlueTenantUrl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ITGlueBaseUrl,
        [Parameter(Mandatory)][securestring]$ITGlueApiKey
    )

    $requestErrors = [System.Collections.Generic.List[string]]::new()
    try {
        $apiKey = [pscredential]::new('user', $ITGlueApiKey).GetNetworkCredential().Password
        # Both resource types expose tenant web URLs. Try contacts first, then
        # locations if contacts are empty, inaccessible, or lack usable URLs.
        foreach ($resource in @('contacts', 'locations')) {
            try {
                $response = Invoke-ITGlueCommandWithRetry -OperationName "IT Glue tenant URL discovery from $resource" -RequestGate (Get-ITGluePasswordRequestGate) -Operation {
                    Invoke-WebRequest -Method Get -Uri "$($ITGlueBaseUrl.TrimEnd('/'))/${resource}?page[size]=10" `
                        -Headers @{ 'x-api-key' = $apiKey } -ContentType 'application/vnd.api+json' -ErrorAction Stop
                }
                if ([int]$response.StatusCode -lt 200 -or [int]$response.StatusCode -ge 300) { throw "HTTP $($response.StatusCode)" }
                $body = ConvertFrom-ITGlueWebResponseJson -Response $response -AsHashtable
                if ($body -isnot [System.Collections.IDictionary] -or -not $body.Contains('data')) {
                    if ($body -is [System.Collections.IDictionary] -and $body['errors']) {
                        throw ($body['errors'] | ConvertTo-Json -Depth 20 -Compress)
                    }
                    throw "IT Glue did not return usable $resource data."
                }
                foreach ($record in @($body['data'])) {
                    if ($null -eq $record) { continue }
                    $attributes = $record['attributes']
                    if ($null -eq $attributes) { continue }
                    # Ordinary url/website fields may point to the customer.
                    # Only IT Glue resource URLs identify the tenant.
                    foreach ($name in @('resource-url', 'resource_url')) {
                        $uri = $null
                        if ([uri]::TryCreate([string]$attributes[$name], [UriKind]::Absolute, [ref]$uri) -and
                            $uri.Scheme -eq 'https' -and -not [string]::IsNullOrWhiteSpace($uri.Host) -and
                            [string]::IsNullOrEmpty($uri.UserInfo)) {
                            $recordType = if ($resource -eq 'contacts') { 'contact' } else { 'location' }
                            return [pscustomobject]@{
                                Success = $true
                                Url = $uri.GetLeftPart([UriPartial]::Authority)
                                Message = "Detected the IT Glue tenant URL from a $recordType resource-url."
                            }
                        }
                    }
                }
            } catch {
                $requestErrors.Add("${resource}: $($_.Exception.Message)")
            }
        }
        $message = 'No sampled contact or location provided a usable resource-url. Set settings.ITGURL to your IT Glue web app URL.'
        if ($requestErrors.Count -gt 0) { $message += ' Discovery request errors: ' + ($requestErrors -join '; ') }
        return [pscustomobject]@{
            Success = $false
            Url = $null
            Message = $message
        }
    } catch {
        return [pscustomobject]@{
            Success = $false
            Url = $null
            Message = "Could not detect the IT Glue tenant URL from contacts or locations. Set settings.ITGURL to your IT Glue web app URL. $($_.Exception.Message)"
        }
    }
}
