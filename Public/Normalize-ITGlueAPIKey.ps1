function Normalize-ITGlueAPIKey {
    <#
    .SYNOPSIS
    Removes copy/paste artifacts from an IT Glue API key.
    .DESCRIPTION
    Preserves ASCII letters, digits, periods, underscores, and hyphens exactly.
    Reports only the number of removed characters, never the key itself.
    This cleanup does not verify that IT Glue accepts the credentials.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ApiKey
    )

    if ([string]::IsNullOrEmpty($ApiKey)) { return '' }

    $normalizedKey = $ApiKey -creplace '[^A-Za-z0-9._-]', ''
    $removedCount = $ApiKey.Length - $normalizedKey.Length
    if ($removedCount -gt 0) {
        Write-Warning "Removed $removedCount unexpected character(s) from the IT Glue API key."
    }
    return $normalizedKey
}
