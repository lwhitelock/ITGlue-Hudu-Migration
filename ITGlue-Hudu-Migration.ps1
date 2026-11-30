param([string]$SettingsFile)

if ($MyInvocation.InvocationName -eq '.') {
    Write-Host "Script was dot-sourced" -ForegroundColor Green
} else {
    Write-Host "Script was executed without dot-sourcing, this is the recommended method of running the script to ensure settings are retained in the session" -ForegroundColor Yellow; write-warning "exiting to prevent issues later on, please dot-source the script by running `. .\ITGlue-Hudu-Migration.ps1` from powershell 7 or using the provided ITGlue-Hudu-Migration.exe frontend.";
    exit 1
}

# Main settings load
. $PSScriptRoot\Initialize-Module.ps1 -InitType 'Full' -SettingsFile $SettingsFile

# Use this to set the context of the script runs

if ($null -eq $MigrationParallelismLimit -or $MigrationParallelismLimit -lt 2 -or $MigrationParallelismLimit -gt 16){$defaultMigrationParallelismLimit = [math]::Min(24, [math]::Max(2, ([Environment]::ProcessorCount - 1) * 2)); $MigrationParallelismLimit = [int]($MigrationParallelismLimit ?? $defaultMigrationParallelismLimit); $MigrationParallelismLimit = [math]::Min(24, [math]::Max(2, $MigrationParallelismLimit));}
$MigrationParallelismLimit = 28
$UseFastArticleContentCommit = $UseFastArticleContentCommit ?? $true; $UseFastLabelCommit = $UseFastLabelCommit ?? $true; $UseFastAssetCommit = $UseFastAssetCommit ?? $true; $UseFastRelationCommit = $UseFastRelationCommit ?? $true; $UseFastArchiveCommit = $UseFastArchiveCommit ?? $true; $HuduFastCommitHeaders = $HuduFastCommitHeaders ?? @{}; $ParalellismSettingsInfo = Get-ParalellismSettingsInfo -MigrationParallelismLimit $MigrationParallelismLimit;

###################### Initial Setup and Confirmations ###############################
Write-Host $InvocationWelcomeText -ForegroundColor Green
write-host $BackupSafetyText -ForegroundColor DarkCyan
Write-Host $LiabilityWarning -ForegroundColor Red

# version checking
$RequiredHuduVersion = [version]"2.48.0"; $DisallowedVersions = @([version]("2.37.0"));
if ($null -eq $CurrentVersion -or $CurrentVersion -lt $RequiredHuduVersion) {
    write-host "Current Hudu version $CurrentVersion is below the required version $RequiredHuduVersion" -ForegroundColor Red
    Stop-ITGlueExportBootstrapJobIfRunning
    exit 1
}
if ($DisallowedVersions -contains [version]($CurrentVersion)) {
    write-host "disallowed version $($CurrentVersion); Please upgrade or downgrade if possible first." -ForegroundColor Red
    Stop-ITGlueExportBootstrapJobIfRunning
    exit 1
} else {write-host "$($CurrentVersion) is allowed!" -ForegroundColor Green}

# Prompt for backups, initialize modules, check versions
$backups=$(if ($true -eq $NonInteractive) {"Y"} else {Read-Host "Y/n"})

write-host "Checking your API keys to make sure they are scoped for password access" -ForegroundColor DarkCyan
$itglueScopeCheck = Test-ITGlueAPIKeyPasswordScope -Detailed
$itglueScopeOk = $itglueScopeCheck.Success
$huduScopeOk = Test-HuduAPIKeyScope
write-host "Hudu API Key Scope for Password Access: $huduScopeOk"
write-host "IT Glue API Key Scope for Password Access: $itglueScopeOk"
if (-not $true -eq $itglueScopeOk -or -not $true -eq $huduScopeOk) {
    if (-not $itglueScopeOk -and -not $itglueScopeCheck.Determined) {
        Write-Host "IT Glue API access could not be verified. Resolve the region, credentials, or access restriction reported above, then run the migration again." -ForegroundColor Red
    } else {
        Write-Host "One or both of your API keys do not have the required scope for password access. Please update the key scopes and try again." -ForegroundColor Red
    }
    Stop-ITGlueExportBootstrapJobIfRunning
    exit 1
}

write-host "Checking your Incoming and Existing Layouts for Possible Layout-Collision" -ForegroundColor DarkCyan
$PreflightFlexLayouts = $null; $PreflightHuduLayouts = $null; $PreflightFlexibleTargetLayouts = @(); $PreflightITGConfigurations = $null; $PreflightConfigurationTargetLayouts = @(); $PreflightOutlierTargetLayouts = @(); $PreflightCollisionFound = $false;
. .\public\Jobs\Check-LayoutCollisions.ps1
if ($PreflightCollisionFound) {
    Write-Host "Exiting before making migration changes because one or more pre-flight asset layout collision checks failed." -ForegroundColor Red
    Stop-ITGlueExportBootstrapJobIfRunning
    exit 1
}

if ($ITGlueExportBootstrapJob) {
    try {
        $ITGlueExportBootstrap = Wait-ITGlueExportBootstrapJob -Job $ITGlueExportBootstrapJob
        $ITGlueExportPath = $ITGlueExportBootstrap.ExportPath
        if ($environmentSettings) {
            $environmentSettings | Add-Member -MemberType NoteProperty -Name ITGlueExportPath -Value $ITGlueExportPath -Force
        }
    } catch {
        Write-Host "Automatic IT Glue export download/extract failed: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}

$resolvedITGlueExportPath = $ITGlueExportPath ?? $environmentSettings.ITGlueExportPath ?? $settings.ITGlueExportPath
$passwordCsvCheck = Confirm-ITGlueExportPasswordCsv `
    -ExportPath $resolvedITGlueExportPath `
    -PasswordsCSVOptional $passwordsCSVOptional `
    -PasswordsCSVOptionalReason $passwordsCSVOptionalReason
$ITGlueExportPath = $passwordCsvCheck.ExportPath
$passwordsCSVPath = $passwordCsvCheck.PasswordsCSVPath
$vaultedCSVPath = $passwordCsvCheck.VaultedCSVPath
$passwordsCSVFound = $passwordCsvCheck.PasswordsCSVFound
$overrideNoPassCSV = $passwordCsvCheck.OverrideNoPassCSV
$VaultedPasswords = @()
$possiblyVaultedPasswords = $false
$uniqueVaultedOrgs = @()
$userVaultedPasswordsDirPresent = $false
$vaultCSVsPresent = @()
$shouldRunVaultJob = $false
if ($environmentSettings) {
    $environmentSettings | Add-Member -MemberType NoteProperty -Name ITGlueExportPath -Value $ITGlueExportPath -Force
}

write-host "Checking available disk space for migration artifacts" -ForegroundColor DarkCyan
$preflightExportPath = $ITGlueExportPath ?? $environmentSettings.ITGlueExportPath ?? $settings.ITGlueExportPath
$preflightTargetPath = $settings.MigrationLogs ?? $environmentSettings.MigrationLogs ?? $MigrationLogs ?? $preflightExportPath
$diskSpaceCheck = Test-ITGlueExportDiskSpace -ExportPath $preflightExportPath -TargetPath $preflightTargetPath -BufferPercent 15 -Detailed
Write-Host $diskSpaceCheck.Message -ForegroundColor $(if ($diskSpaceCheck.Success) { 'Green' } else { 'Red' })
if (-not $diskSpaceCheck.Success) {
    Write-Host "Exiting before making migration changes. Free up space on the target drive or move MigrationLogs to a drive with enough space." -ForegroundColor Red
    exit 1
}
if ($diskSpaceCheck.EnumerationErrorCount -gt 0) {
    Write-Warning "Could not read $($diskSpaceCheck.EnumerationErrorCount) item(s) while estimating export size. Disk space estimate may be low."
}

$estimateParams = @{
    ExportPath         = $ITGlueExportPath
    ITGBaseURI         = $ITGAPIEndpoint
    CommitWorkerCount  = $MigrationParallelismLimit
}
if ($false -eq $importPasswordFolders) {
    $estimateParams['PasswordFolderCount'] = 0
}
$estimatedJobDuration = Get-ITGlueMigrationETA @estimateParams
$estimateGeneratedAt = Get-Date
$estimatedCompletionAt = $estimateGeneratedAt + $estimatedJobDuration
Write-Host "Your Migration is estimated to finish some time around $estimatedCompletionAt or about $($estimatedJobDuration.TotalHours) hours from now using $($estimateParams.CommitWorkerCount) commit worker(s)"

$huduCoreFeatureCheck = Test-HuduMigrationCoreFeatureAvailability `
    -ImportCompanies $ImportCompanies `
    -ImportLocations $ImportLocations `
    -ImportDomains $ImportDomains `
    -ImportConfigurations $ImportConfigurations `
    -ImportContacts $ImportContacts `
    -ImportFlexibleAssetLayouts $ImportFlexibleAssetLayouts `
    -ImportFlexibleAssets $ImportFlexibleAssets `
    -ImportArticles $ImportArticles `
    -ImportPasswords $ImportPasswords `
    -ImportPasswordFolders $importPasswordFolders `
    -ImportChecklists $importChecklists `
    -ImportConfigInterfaces $ImportConfigInterfaces `
    -Detailed

foreach ($featureCheck in @($huduCoreFeatureCheck.Features)) {
    $status = if ($true -eq $featureCheck.Available) { 'Yes' } else { 'No' }
    $color = if ($true -eq $featureCheck.Available) { 'Cyan' } else { 'Yellow' }
    Write-Host "$($featureCheck.DisplayName) feature is enabled in Hudu? $status; Needed for: $($featureCheck.Reason)" -ForegroundColor $color
}

if (-not $huduCoreFeatureCheck.Success) {
    foreach ($disabledFeature in @($huduCoreFeatureCheck.DisabledFeatures)) {
        Write-Warning "$($disabledFeature.DisplayName) is required for $($disabledFeature.Reason), but that Hudu core feature is disabled or unavailable."
    }
    Write-Warning "Please have your Hudu administrator enable the necessary core features, or disable the related migration option(s), then run the migration again."
    Stop-ITGlueExportBootstrapJobIfRunning
    exit 1
}

$convertStandalonePhotoArticles = $convertStandalonePhotoArticles ?? $true
if ((Test-HuduMigrationSettingEnabled $ImportArticles) -and (Test-HuduMigrationSettingEnabled $convertStandalonePhotoArticles)) {
    $photoFeatureAvailable = try {
        Get-HuduFeatureAvailability -Core_Feature Photo
    } catch {
        Write-Warning "Could not verify Hudu Photo feature availability for standalone image article conversion: $($_.Exception.Message)"
        $false
    }

    if ($true -ne $photoFeatureAvailable) {
        $convertStandalonePhotoArticles = $false
        Write-Warning "Hudu Photo feature is disabled or unavailable. Standalone image articles will remain as article attachment placeholders instead of being converted to Hudu photos."
    } else {
        Write-Host "Photo feature is enabled in Hudu? Yes; Needed for: standalone image article conversion" -ForegroundColor Cyan
    }
}

if ($true -eq $allowSettingFlagsAndTypes){. .\Public\Jobs\Get-UserFlagPreferences.ps1} else {$allowSettingFlagsAndTypes = $false; $flagPasswordsByType = $false; $ObjectFlagMap = @{};}

if ($backups -notin @("Y", "y")) {
    Write-Host "Please take a backup and run the script again"
    exit 1
}


$ResumeFound = $false
if (Test-Path -LiteralPath $MigrationLogs -PathType Container) {
    $hasSavedMigrationLogs = Test-MigrationRunLogs $MigrationLogs
    if (-not $hasSavedMigrationLogs) {
        Write-Host "New migration log directory: $MigrationLogs" -ForegroundColor Green
    } elseif ($ResumePrevious -eq $true) {
        Write-Host "A previous attempt has been found job will be resumed from the last successful section" -ForegroundColor Green
        $ResumeFound = $true
    } else {
        Write-Host "A previous attempt has been found, resume is disabled so this will be lost, if you haven't reverted to a snapshot, a resume is recommended" -ForegroundColor Red
        Write-TimedMessage -Timeout 12 -Message "Press any key to continue or ctrl + c to quit and edit the ResumePrevious setting" -DefaultResponse "proceed with new migration, do not resume"
        $ResumeFound = $false
    }
} else {
    Write-Host "No previous runs found creating log directory"
    $null = New-Item "$MigrationLogs" -ItemType "directory"
    $ResumeFound = $false
}

$ScriptStartTime = $(Get-Date)
Write-Host "Safety Tests have passed! Starting migration $ScriptStartTime"
$JobStartTime = $JobStartTime ?? @{}
$MigrationJobTimeline = $MigrationJobTimeline ?? [System.Collections.ArrayList]@()

# Setup some variables
$MatchedInterfaces = [System.Collections.ArrayList]@()
$ManualActions = [System.Collections.ArrayList]@()
$MergedOrganizationSettings = @{Types        = @(); TargetCompany = $null;}; $ITGLocationsHashTable = @{};
$MatchedPasswordFolders = $MatchedPasswordFolders ?? @(); $preloadedPassFolders = $preloadedPassFolders ?? @{}; $ITGlueSSLCerts = @(); $objectFlagMap = $objectFlagMap ?? @{};
$MatchedChecklists = $MatchedChecklists ?? @(); $ITGlueRawChecklists = $ITGlueRawChecklists ?? @(); $ITglueChecklists = $ITglueChecklists ?? [System.Collections.ArrayList]@(); 
$errorsfolder = if ($errorsfolder) {$errorsfolder} else {(Get-EnsuredPath -path $(join-path $(Resolve-Path .).path "debug"))}
try {$migrationrecord = Set-MigrationRecord} catch {}

############################### Companies ###############################

#Grab existing companies in Hudu
$HuduCompanies = Get-HuduCompanies

#Check for Company Resume
if ($ResumeFound -eq $true -and (Test-Path "$MigrationLogs\Companies.json")) {
    Write-Host "Loading Previous Companies Migration"
    $MatchedCompanies = Get-Content "$MigrationLogs\Companies.json" -raw | Out-String | ConvertFrom-Json
} else {
    $null = Start-MigrationJob -Name "Companies"
    #Import Companies
    Write-Host "Fetching Companies from IT Glue" -ForegroundColor Green
    $CompanySelect = { (Get-ITGlueOrganizations -page_size 1000 -page_number $i).data }
    $ITGCompanies = Import-ITGlueItems -ItemSelect $CompanySelect
    $ITGCompaniesFromCSV = Import-CSV (Join-Path -Path $ITGlueExportPath -ChildPath "organizations.csv")
    Write-Host "$($ITGCompanies.count) ITG Glue Companies Found" 

    if ($ScopedMigration) {
        $OriginalCompanyCount = $($ITGcompanies.count)
        Write-Host "Setting companies to those in scope..." -foregroundcolor Yellow 
        if ($null -ne $Prescoped) {
            $ITGCompanies = Set-PredefinedScope -AllITGCompanies $ITGCompanies -Prescoped $Prescoped -InternalCompany $InternalCompany
        } else {
            $ITGCompanies = Set-MigrationScope -AllITGCompanies $ITGCompanies -InternalCompany $InternalCompany
        }
        $ScopedCompanyIds = $ITGCompanies.id
        Write-Host "Companies scoped... $OriginalCompanyCount => $($Itgcompanies.count)"
    }
    $uniqueOrgTypes = $($ITGCompanies.attributes.'organization-type-name' | Select-Object -unique)
    if ($true -eq $MergedOrganizationTypes){
        $MergedOrganizationSettings.Types+=$(select-objectfromlist -objects $uniqueOrgTypes -message "Select a type to include in type-scoping (from ITGlue). These company types will be attributed to a single company.")
        $MergedOrganizationSettings.TargetCompany = $(Get-HuduCompanies -id $(read-host "To which company will you be scoping $($MergedOrganizationSettings.types) to? [enter company id]"))
        Write-Host "$($($MergedOrganizationSettings.Types | ForEach-Object { $_ }) -join ', ') org types in ITGlue will be attributed to $($MergedOrganizationSettings.TargetCompany.name) in Hudu."
        if ($null -ne $MergedOrganizationSettings.TargetCompany){
            foreach ($kind in $uniqueOrgTypes){
                if ($MergedOrganizationSettings.Types -contains $kind){
                    Write-Host "$($($ITGCompanies | where-object {"$($_.attributes.'organization-type-name')" -eq $kind}).count) of $kind will be migrated to $($MergedOrganizationSettings.TargetCompany.name)" -ForegroundColor Yellow 
                } else {
                    Write-Host "$($($ITGCompanies | where-object {"$($_.attributes.'organization-type-name')" -eq $kind}).count) of $kind will be migrated in the typical fashion" -ForegroundColor Green
                }
            }
    }}
    if ($MergedOrganizationSettings.Types.Count -gt 0 -and -not $MergedOrganizationSettings.TargetCompany){
        Write-Host "Youve designated $($MergedOrganizationSettings.Types.Count) company types to be merged into hudu, but don't have a valid company. Verify that a hudu company exists with the ID that you elected to merge into"
        exit 1
    }
    $ITGCompaniesHashTable = @{}


    Write-Host "Matching $($ITGCompanies.Count) IT Glue companies using a normalized Hudu company name lookup" -ForegroundColor Cyan
    $nameTracker = @{}
    $HuduCompanyNameLookup = New-HuduCompanyNameLookup -Companies @($HuduCompanies)
    $internalCompanyNameKey = Get-HuduCompanyNameKey $InternalCompany
    $reservedCompanyNames = @{}
    foreach ($sourceCompany in $ITGCompanies) {
        $reservedCompanyNames[(Get-HuduCompanyNameKey $sourceCompany.attributes.name)] = $true
    }
    $MatchedCompanies = foreach ($itgcompany in $ITGCompanies) {
        $originalName = $itgcompany.attributes.name
        $nameKey = Get-HuduCompanyNameKey $originalName
        if (-not $nameKey) { throw "IT Glue organization $($itgcompany.id) has a blank company name." }

        # Allocate duplicate suffixes using the same comparison as matching.
        # Also reserve actual source names so A, A, A-1 cannot both become A-1.
        $uniqueName = $originalName
        $uniqueKey = $nameKey
        $suffix = 0
        if ($nameTracker.ContainsKey($uniqueKey)) {
            do {
                $suffix++
                $uniqueName = "$($originalName.TrimEnd())-$suffix"
                $uniqueKey = Get-HuduCompanyNameKey $uniqueName
            } while ($nameTracker.ContainsKey($uniqueKey) -or $reservedCompanyNames.ContainsKey($uniqueKey))
        }
        $nameTracker[$uniqueKey] = $true

        if ($MergedOrganizationSettings.Types -contains "$($itgcompany.attributes.'organization-type-name')"){
            $HuduCompany = $MergedOrganizationSettings.TargetCompany
        } else {
            $HuduCompany = Find-HuduCompanyNameMatch -Name $uniqueName -Lookup $HuduCompanyNameLookup
        }

        $intCompany = $internalCompanyNameKey -ceq $nameKey

        if ($HuduCompany) {
            [PSCustomObject]@{
                "CompanyName"       = $uniqueName
                "ITGID"             = $itgcompany.id
                "HuduID"            = $HuduCompany.id
                "Matched"           = $true
                "InternalCompany"   = $intCompany
                "HuduCompanyObject" = $HuduCompany
                "ITGCompanyObject"  = $itgcompany
                "Imported"          = "Pre-Existing"
            }
        } else {
            [PSCustomObject]@{
                "CompanyName"       = $uniqueName
                "ITGID"             = $itgcompany.id
                "HuduID"            = ""
                "Matched"           = $false
                "InternalCompany"   = $intCompany
                "HuduCompanyObject" = ""
                "ITGCompanyObject"  = $itgcompany
                "Imported"          = ""
            }
        }
    }
    foreach ($ITGC in $MatchedCompanies) {
        $ITGCompaniesHashTable[$ITGC.itgid] = $ITGC
    }
    # Check if the internal company was found and that there was only 1 of them
    $PrimaryCompany = @($MatchedCompanies | Where-Object { $null -ne $_ -and $_.InternalCompany -eq $true } | Sort-Object CompanyName)

    if ($PrimaryCompany.Count -ne 1 -and -not ($PlaceInternalDocsInInternalCompany ?? $false)) {
        try {
            $PrimaryCompany = @(Resolve-InternalCompany -Companies $MatchedCompanies -InternalCompany $InternalCompany -NonInteractive:($NonInteractive ?? $false))
        } catch {
            Write-Host $_.Exception.Message -ForegroundColor Red
            exit 1
        }
    }

    # Lets confirm it is the correct one
    if ($PrimaryCompany.Count -eq 1) {
        Write-Host "Your Internal Company has been matched to: $($PrimaryCompany[0].CompanyName) in IT Glue. $(if ($true -eq $PlaceInternalDocsInInternalCompany){'The articles under this company will stay in that company in Hudu'} else {'The articles under this company will be migrated to the Global KB in Hudu'})" -ForegroundColor Green
        if ($true -eq $PlaceInternalDocsInInternalCompany){Write-TimedMessage -Message "Internal Company Correct? Press Return to continue or CTRL+C to quit if this is not correct" -Timeout 12 -DefaultResponse "Assuming found match on '$($PrimaryCompany[0].CompanyName)' is correct."}
    } else {
        Write-Host 'Internal company matching is optional when documents stay under their companies in Hudu.' -ForegroundColor Green
    }

    Write-Host "Matched Companies (Already exist so will not be migrated)"
    $MatchedCompanies | Sort-Object CompanyName | Where-Object { $_.Matched -eq $true } | Select-Object CompanyName | Format-Table

    Write-Host "Unmatched Companies"
    $MatchedCompanies | Sort-Object CompanyName | Where-Object { $_.Matched -eq $false } | Select-Object CompanyName | Format-Table

    #Import Locations
    Write-Host "Fetching Locations from IT Glue" -ForegroundColor Green
    $LocationsSelect = { (Get-ITGlueLocations -page_size 1000 -page_number $i -include related_items).data }
    $ITGLocations = Import-ITGlueItems -ItemSelect $LocationsSelect
    if ($ScopedMigration) {
        $OriginalLocationsCount = $($ITGLocations.count)
        Write-Host "Setting locations to those in scope..." -foregroundcolor Yellow
        $ITGLocations         = $ITGLocations | Where-Object { $ScopedCompanyIds -contains $_.attributes.'organization-id' }
        Write-Host "locations scoped... $OriginalLocationsCount => $($ITGLocations.count)"
    }

    # Import Companies
    $UnmappedCompanyCount = ($MatchedCompanies | Where-Object { $_.Matched -eq $false } | measure-object).count
    if ($ImportCompanies -eq $true -and $UnmappedCompanyCount -gt 0) {
	
        $importCOption = Get-ImportMode -ImportName "Companies"
	
        if (($importCOption -eq "A") -or ($importCOption -eq "S") ) {		
            foreach ($unmatchedcompany in ($MatchedCompanies | Where-Object { $_.Matched -eq $false })) {

                $unmatchedcompany.ITGCompanyObject.attributes.'quick-notes' = ($ITGCompaniesFromCSV | Where-Object {$_.id -eq $unmatchedcompany.ITGID}).quick_notes
                $unmatchedcompany.ITGCompanyObject.attributes.alert = ($ITGCompaniesFromCSV | Where-Object {$_.id -eq $unmatchedcompany.ITGID}).alert
                Confirm-Import -ImportObjectName $($unmatchedcompany.CompanyName) -ImportObject $unmatchedcompany -ImportSetting $importCOption
						
                Write-Host "Starting $($unmatchedcompany.CompanyName)"
                $PrimaryLocation = @($ITGLocations | Where-Object { $unmatchedcompany.ITGID -eq $_.attributes."organization-id" -and $_.attributes.primary -eq $true })
                
                #Check for alerts in ITGlue on the organization
                if ($ITGlueAlert = $unmatchedcompany.ITGCompanyObject.attributes.alert) {
                    $CompanyNotes = "<div class='callout callout-warning'>$ITGlueAlert</div>" + $unmatchedcompany.ITGCompanyObject.attributes."quick-notes"
                } else {
                    $CompanyNotes = $unmatchedcompany.ITGCompanyObject.attributes."quick-notes"
                }

                $CompanySplat = @{
                    "name"        = $unmatchedcompany.CompanyName
                    "nickname"    = $unmatchedcompany.ITGCompanyObject.attributes."short-name"
                    "notes"       = $CompanyNotes
                    "CompanyType" = $unmatchedcompany.ITGCompanyObject.attributes.'organization-type-name'
                }
                if ($PrimaryLocation.count -eq 1) {
                    $CompanySplat += @{
                        "address_line_1" = $PrimaryLocation.attributes."address-1"
                        "address_line_2" = $PrimaryLocation.attributes."address-2"
                        "city"           = $PrimaryLocation.attributes.city
                        "state"          = $PrimaryLocation.attributes."region-name"
                        "zip"            = $PrimaryLocation.attributes."postal-code"
                        "country_name"   = $PrimaryLocation.attributes."country-name"
                        "phone_number"   = $PrimaryLocation.attributes.phone
                        "fax_number"     = $PrimaryLocation.attributes.fax
                    }
                } else {
                    Write-Host "No Location Found, creating company without address details"
                }

                $HuduNewCompany = $null
                $companyResult = New-HuduMigrationCompany -CompanySplat $CompanySplat -CompanyLookup $HuduCompanyNameLookup
                $HuduNewCompany = $companyResult.Company
                $unmatchedcompany.matched = $true
                $unmatchedcompany.HuduID = $HuduNewCompany.id
                $unmatchedcompany.HuduCompanyObject = $HuduNewCompany
                $unmatchedcompany.Imported = if ($companyResult.Created) { 'Created-By-Script' } else { 'Pre-Existing' }
                $HuduCompanies = @($HuduCompanies) + @($HuduNewCompany)
                if ($companyResult.Created) {
                    $CompaniesMigrated = $CompaniesMigrated + 1
                    Write-host "$($unmatchedcompany.CompanyName) Has been created in Hudu"
                } else {
                    Write-Host "$($unmatchedcompany.CompanyName) matched to existing Hudu company ID $($HuduNewCompany.id)"
                }
                Write-Host ""
            }
		
        }
		

    } else {
        if ($UnmappedCompanyCount -eq 0) {
            Write-Host "All Companies matched, no migration required" -foregroundcolor green
        } else {
            Write-Host "Warning Import Companies is set to disabled so the above unmatched companies will not have data migrated" -foregroundcolor red
            Write-TimedMessage -Message "Press any key to continue or CTRL+C to quit" -DefaultResponse "continue and wrap-up companies, please." -Timeout 6
        }
    }

    # Save the results to resume from if needed
    $MatchedCompanies | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\Companies.json"
    Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Companies Migrated Continue?"  -DefaultResponse "continue to Locations, please."


}
$PrimaryCompany = @($MatchedCompanies | Where-Object { $null -ne $_ -and $_.InternalCompany -eq $true })
if ($PrimaryCompany.Count -eq 1) { $InternalCompany = $PrimaryCompany[0].CompanyName }
$CompaniesToMigrate = $MatchedCompanies | Sort-Object CompanyName | Where-Object { $_.Matched -eq $true }
$HuduCompanies = Get-HuduCompanies

if (-not ([string]::IsNullOrWhiteSpace($ItglueJWT)) -and ($true -eq $importPasswordFolders -or $true -eq $importChecklists)) {
    Write-Host "Since you have provided a JWT token and have checklist or password folder import enabled, we will preload these items from ITGlue before your credential becomes stale." -ForegroundColor Green
    . $PSScriptRoot\Public\Jobs\Preload-JWTOnlyItems.ps1
}

############################### Locations ###############################
#Check for Location Resume
if ($ResumeFound -eq $true -and (Test-Path "$MigrationLogs\Locations.json")) {
    Write-Host "Loading Previous Locations Migration"
    $MatchedLocations = Get-Content "$MigrationLogs\Locations.json" -raw | Out-String | ConvertFrom-Json -depth 100
} else {
    $null = Start-MigrationJob -Name "Locations"
    $ITGLocations = $ITGLocations |select @{n='HuduCompanyId';e={ $ITGCompaniesHashTable["$($_.attributes.'organization-id')"].huduid}},*

    $LocHuduItemFilter = { ($_.name -eq $itgimport.attributes.name -and $_.company_id -eq $itgimport.HuduCompanyId)`
            -or ($ITGPrimaryLocationNames -contains $itgimport.attributes.name -and $HuduPrimaryLocationNames -contains $_.name -and $_.company_id -eq $itgimport.HuduCompanyId)`
            -or ($itgimport.attributes.primary -eq $true -and $HuduPrimaryLocationNames -contains $_.name -and $_.company_id -eq $itgimport.HuduCompanyId) }

    $LocImportEnabled = $ImportLocations
    $LocMigrationName = "Locations"
    $LocAssetLayoutFields = New-MigrationLayoutFields -LayoutType Locations

    if ($settings.IncludeITGlueID -and $true -eq $settings.IncludeITGlueID){
        $LocAssetLayoutFields+=@{
            label        = 'ITGlue ID'
            field_type   = 'Text'
            show_in_list = 'false'
            position     = 502}
        $LocAssetFieldsMap = { @{ 
            'address 1'   = $unmatchedImport."ITGObject".attributes."address-1"
            'address 2'   = $unmatchedImport."ITGObject".attributes."address-2"
            'city'        = $unmatchedImport."ITGObject".attributes."city"
            'postal code' = $unmatchedImport."ITGObject".attributes."postal-code"
            'region'      = $unmatchedImport."ITGObject".attributes."region-name"
            'country'     = $unmatchedImport."ITGObject".attributes."country-name"
            'phone'       = $unmatchedImport."ITGObject".attributes."phone"
            'fax'         = $unmatchedImport."ITGObject".attributes."fax"
            'notes'       = $unmatchedImport."ITGObject".attributes."notes"
            'ITG Date Created'          = $unmatchedImport."ITGObject".attributes."created-at"
            'ITG Date Last Updated'     = $unmatchedImport."ITGObject".attributes."updated-at"
            'ITGlue ID'   = $unmatchedImport."ITGObject".id
        } }            
    } else {
        $LocAssetFieldsMap = { @{ 
            'address 1'   = $unmatchedImport."ITGObject".attributes."address-1"
            'address 2'   = $unmatchedImport."ITGObject".attributes."address-2"
            'city'        = $unmatchedImport."ITGObject".attributes."city"
            'postal code' = $unmatchedImport."ITGObject".attributes."postal-code"
            'region'      = $unmatchedImport."ITGObject".attributes."region-name"
            'country'     = $unmatchedImport."ITGObject".attributes."country-name"
            'phone'       = $unmatchedImport."ITGObject".attributes."phone"
            'fax'         = $unmatchedImport."ITGObject".attributes."fax"
            'notes'       = $unmatchedImport."ITGObject".attributes."notes"		
            'ITG Date Created'          = $unmatchedImport."ITGObject".attributes."created-at"
            'ITG Date Last Updated'     = $unmatchedImport."ITGObject".attributes."updated-at"
        } }
    }


    $LocImportSplat = @{
        AssetFieldsMap        = $LocAssetFieldsMap
        AssetLayoutFields     = $LocAssetLayoutFields
        ImportIcon            = $LocImportIcon
        ImportEnabled         = $LocImportEnabled
        HuduItemFilter        = $LocHuduItemFilter
        ImportAssetLayoutName = $LocImportAssetLayoutName
        ItemSelect            = $LocItemSelect
        MigrationName         = $LocMigrationName
        ITGImports            = $ITGLocations

    }

    #Import Locations
    $MatchedLocations = Import-Items @LocImportSplat

    # Save the results to resume from if needed
    $($MatchedLocations ?? @()) | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\Locations.json"
    # add labels for primary locations
    $primaryLocations = $matchedlocations | Where-Object { $_.ITGObject.attributes.primary -eq $true -and $null -ne $_.HuduObject -and $null -ne $_.HuduObject.Id }
    if ($primaryLocations -and $primaryLocations.count -gt 0) {
        $LocationLabelTypeCache = @{}
        $LocationLabelRequests = foreach ($primaryLocation in $primaryLocations) {
            [pscustomobject]@{
                LabelName  = "Primary $LocImportAssetLayoutName"
                RecordType = 'Asset'
                RecordId   = $primaryLocation.HuduObject.id
                RecordName = $primaryLocation.Name
            }
        }
        $LocationLabelResults = Add-HuduMigrationLabels -Labels @($LocationLabelRequests) -LabelTypeCache $LocationLabelTypeCache -ThrottleLimit $MigrationParallelismLimit -UseFastLabelCommit $UseFastLabelCommit -CustomHeaders $HuduFastCommitHeaders
        $LocationLabelResults | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\LocationLabels.json"
    } else {
        $primaryLocations = @()
        $LocationLabelResults = @()
    }


    $LocationLayout = Get-HuduAssetLayouts -name $LocImportAssetLayoutName
    if ($null -ne $LocationLayout -and $null -ne $LocationLayout.id) {
        try {set-huduassetlayout -id $LocationLayout.id -isLocation $true} catch {}
    }


    Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Locations Migrated Continue?"  -DefaultResponse "continue to Websites, please."

}
Start-PreloadedRelationDataJob -RelationType Locations -ItgObjects @($MatchedLocations) -ITGKey $ITGKey -ITGAPIEndpoint $ITGAPIEndpoint -MigrationLogs $MigrationLogs -ScriptRoot (Join-Path $PSScriptRoot 'Public') -Force:($ResumeFound -ne $true) | Out-Null
$ITGLocationsHashTable = @{}
foreach ($ITGL in $($MatchedLocations ?? @())) {
    $ITGLocationsHashTable["$($ITGL.itgid)"] = $ITGL
}

############################### Websites ###############################

#Check for Website Resume
if ($ResumeFound -eq $true -and (Test-Path "$MigrationLogs\Websites.json")) {
    Write-Host "Loading Previous Websites Migration"
    $MatchedWebsites = Get-Content "$MigrationLogs\Websites.json" -raw | Out-String | ConvertFrom-Json
} else {
    $null = Start-MigrationJob -Name "Websites"
    #Grab existing Websites in Hudu
    $HuduWebsites = Get-HuduWebsites

    #Import Websites
    Write-Host "Fetching Domains from IT Glue" -ForegroundColor Green
    $DomainSelect = { (Get-ITGlueDomains -page_size 1000 -page_number $i).data }
    $ITGDomains = Import-ITGlueItems -ItemSelect $DomainSelect

    if ($ScopedMigration) {
        $OriginalDomainsCount = $($ITGDomains.count)
        Write-Host "Setting domains to those in scope..." -foregroundcolor Yellow
        $ITGDomains          = $ITGdomains | Where-Object { $ScopedCompanyIds -contains $_.attributes.'organization-id' }
        Write-Host "domains scoped... $OriginalDomainsCount => $($ITGDomains.count)"
    }

    Write-Host "$($ITGDomains.count) ITG Glue Domains Found" 

    $MatchedWebsites = foreach ($itgdomain in $ITGDomains ) {
        $HuduWebsite = $HuduWebsites | Where-Object { ($_.name -eq "https://$($itgdomain.attributes.name)" -and $_.company_name -eq $itgdomain.attributes."organization-name") }
        if ($HuduWebsite) {
            [PSCustomObject]@{
                "Name"       = $itgdomain.attributes.name
                "ITGID"      = $itgdomain.id
                "HuduID"     = $HuduWebsite.id
                "Matched"    = $true
                "HuduObject" = $HuduWebsite
                "ITGObject"  = $itgdomain
                "Imported"   = "Pre-Existing"

            }
        } else {
            [PSCustomObject]@{
                "Name"       = $itgdomain.attributes.name
                "ITGID"      = $itgdomain.id
                "HuduID"     = ""
                "Matched"    = $false
                "HuduObject" = ""
                "ITGObject"  = $itgdomain
                "Imported"   = ""
            }
        }
    }


    Write-Host "Matched Websites / Domains (Already exist so will not be migrated)"
    $MatchedWebsites | Sort-Object Name | Where-Object { $_.Matched -eq $true } | Select-Object Name | Format-Table

    Write-Host "Unmatched Websites / Domains"
    $MatchedWebsites | Sort-Object Name | Where-Object { $_.Matched -eq $false } | Select-Object Name | Format-Table

    $UnmappedWebsiteCount = ($MatchedWebsites | Where-Object { $_.Matched -eq $false } | measure-object).count

    if ($ImportDomains -eq $true -and $UnmappedWebsiteCount -gt 0) {

        $importOption = Get-ImportMode -ImportName "Websites / Domains"

        if (($importOption -eq "A") -or ($importOption -eq "S") ) {		

            foreach ($company in $CompaniesToMigrate) {
                Write-Host "Migrating $($company.CompanyName)" -ForegroundColor Green

                foreach ($unmatchedWebsite in ($MatchedWebsites | Where-Object { $_.Matched -eq $false -and $company.ITGCompanyObject.id -eq $_."ITGObject".attributes."organization-id" })) {
				

                    Confirm-Import -ImportObjectName "$($unmatchedWebsite.Name)" -ImportObject $unmatchedWebsite -ImportSetting $ImportOption

                    Write-Host "Starting $($unmatchedWebsite.Name);"
                    $HuduNewWebsite = New-HuduWebsite -name "https://$($unmatchedWebsite.ITGObject.attributes.name)" `
                                                -notes $unmatchedWebsite.ITGObject.attributes.notes `
                                                -paused $DisableWebsiteMonitoring `
                                                -companyid $company.HuduCompanyObject.ID `
                                                -DisableDNS $DisableWebsiteMonitoring.ToString().ToLower() `
                                                -DisableSSL $DisableWebsiteMonitoring.ToString().ToLower() `
                                                -DisableWhois $DisableWebsiteMonitoring.ToString().ToLower()


                    $unmatchedWebsite.matched = $true
                    $unmatchedWebsite.HuduID = $HuduNewWebsite.id
                    $unmatchedWebsite."HuduObject" = $HuduNewWebsite
                    $unmatchedWebsite.Imported = "Created-By-Script"

                    $ImportsMigrated = $ImportsMigrated + 1

                    Write-host "$($unmatchedWebsite.Name) Has been created in Hudu"
                }
            }
        }


    } else {
        if ($UnmappedWebsiteCount -eq 0) {
            Write-Host "All $MigrationName matched, no migration required" -foregroundcolor green
        } else {
            Write-TimedMessage -Timeout 3 -Message "Warning Import Websites is set to disabled so the above unmatched Websites will not have data migrated... Press any key to continue or CTRL+C to quit"  -DefaultResponse "continue and wrap-up Websites, please."
        }
    }

    # Save the results to resume from if needed
    $MatchedWebsites | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\Websites.json"
    Write-TimedMessage -Timeout 3 -Message  "Snapshot Point: Websites Migrated Continue?"  -DefaultResponse "continue to Configurations, please."

}




		
############################### Configurations ###############################
	
$ConfigMigrationName = $ConfigMigrationName ?? "Configurations"
$ConfigImportAssetLayoutName = $ConfigImportAssetLayoutName ?? "$($ConfigurationPrefix)Configurations"
	
#Check for Configuration Resume
if ($ResumeFound -eq $true -and (Test-Path "$MigrationLogs\Configurations.json")) {
    Write-Host "Loading Previous Configurations Migration"
    $MatchedConfigurations = Get-Content "$MigrationLogs\Configurations.json" -raw | Out-String | ConvertFrom-Json -depth 100
} else {
    $null = Start-MigrationJob -Name "Configurations"

    #Get Configurations from IT Glue
    Write-Host "Fetching Configurations from IT Glue" -ForegroundColor Green
    if ($PreflightITGConfigurations) {
        $ITGConfigurations = $PreflightITGConfigurations
        Write-Host "Using IT Glue configurations retrieved during pre-flight." -ForegroundColor DarkGray
    } else {
        $ConfigurationsSelect = { (Get-ITGlueConfigurations -page_size 1000 -page_number $i -include related_items).data }
        $ITGConfigurations = Import-ITGlueItems -ItemSelect $ConfigurationsSelect
    }
    $ITGConfigurations = $ITGConfigurations |select @{n='HuduCompanyId';e={ $ITGCompaniesHashTable["$($_.attributes.'organization-id')"].huduid}},*
    if ($ScopedMigration) {
        $OriginalConfigurationCount = $($ITGConfigurations.count)
        Write-Host "Setting configurations to those in scope..." -foregroundcolor Yellow        
        $ITGConfigurations    = $ITGConfigurations | Where-Object { $ScopedCompanyIds -contains $_.attributes.'organization-id' }
        Write-Host "configurations scoped... $OriginalConfigurationCount => $($ITGConfigurations.count)"
    }

    $ConfigAssetLayoutFields = New-MigrationLayoutFields -LayoutType Configurations
    $null = Add-HuduLocationAssetTagLayoutField -AssetLayoutFields ([ref]$ConfigAssetLayoutFields) -Position 21 -LayoutName $ConfigImportAssetLayoutName
    $ConfigHuduItemFilter = { ($_.name -eq $itgimport.attributes.name -and $_.company_id -eq $itgimport.HuduCompanyId) }
	
    $ConfigImportEnabled = $ImportConfigurations
    if ($settings.IncludeITGlueID -and $true -eq $settings.IncludeITGlueID){
        $ConfigAssetLayoutFields+=@{
            label        = 'ITGlue ID'
            field_type   = 'Text'
            show_in_list = 'false'
            position     = 502}
        $ConfigAssetFieldsMap = {
            $AssetFields = @{
            'hostname'                  = $unmatchedImport."ITGObject".attributes."hostname"
            'primary ip'                = $unmatchedImport."ITGObject".attributes."primary-ip"
            'mac address'               = $unmatchedImport."ITGObject".attributes."mac-address"
            'default gateway'           = $unmatchedImport."ITGObject".attributes."default-gateway"
            'serial number'             = $unmatchedImport."ITGObject".attributes."serial-number"
            'asset tag'                 = $unmatchedImport."ITGObject".attributes."asset-tag"
            'position'                  = $unmatchedImport."ITGObject".attributes."position"
            'installed by'              = $unmatchedImport."ITGObject".attributes."installed-by"
            'purchased by'              = $unmatchedImport."ITGObject".attributes."purchased-by"
            'notes'                     = $unmatchedImport."ITGObject".attributes."notes"
            'operating system notes'    = $unmatchedImport."ITGObject".attributes."operating-system-notes"
            'warranty expires at'       = $unmatchedImport."ITGObject".attributes."warranty-expires-at"
            'installed at'              = $unmatchedImport."ITGObject".attributes."installed-at"
            'purchased at'              = $unmatchedImport."ITGObject".attributes."purchased-at"
            'configuration type name'   = $unmatchedImport."ITGObject".attributes."configuration-type-name"
            'configuration type kind'   = $unmatchedImport."ITGObject".attributes."configuration-type-kind"
            'manufacturer name'  		= $unmatchedImport."ITGObject".attributes."manufacturer-name"			
            # 'configuration status_name' = $unmatchedImport."ITGObject".attributes."configuration-status-name"
            'operating system name'     = $unmatchedImport."ITGObject".attributes."operating-system-name"
            'model name'                = $unmatchedImport."ITGObject".attributes."model-name"
            'contact name'              = $unmatchedImport."ITGObject".attributes."contact-name"
            'ITG Date Created'          = $unmatchedImport."ITGObject".attributes."created-at"	
            'ITG Date Last Updated'     = $unmatchedImport."ITGObject".attributes."updated-at"            
            'ITGlue ID'                 = $unmatchedImport."ITGObject".id
            }
            $LocationAssetTagValue = Get-HuduLocationAssetTagValue -ITGLocationId $unmatchedImport."ITGObject".attributes.'location-id'
            if ($LocationAssetTagValue) {
                $AssetFields['location'] = $LocationAssetTagValue
            }
            $AssetFields
        }
    } else {
        $ConfigAssetFieldsMap = {
            $AssetFields = @{
            'hostname'                  = $unmatchedImport."ITGObject".attributes."hostname"
            'primary ip'                = $unmatchedImport."ITGObject".attributes."primary-ip"
            'mac address'               = $unmatchedImport."ITGObject".attributes."mac-address"
            'default gateway'           = $unmatchedImport."ITGObject".attributes."default-gateway"
            'serial number'             = $unmatchedImport."ITGObject".attributes."serial-number"
            'asset tag'                 = $unmatchedImport."ITGObject".attributes."asset-tag"
            'position'                  = $unmatchedImport."ITGObject".attributes."position"
            'installed by'              = $unmatchedImport."ITGObject".attributes."installed-by"
            'purchased by'              = $unmatchedImport."ITGObject".attributes."purchased-by"
            'notes'                     = $unmatchedImport."ITGObject".attributes."notes"
            'operating system notes'    = $unmatchedImport."ITGObject".attributes."operating-system-notes"
            'warranty expires at'       = $unmatchedImport."ITGObject".attributes."warranty-expires-at"
            'installed at'              = $unmatchedImport."ITGObject".attributes."installed-at"
            'purchased at'              = $unmatchedImport."ITGObject".attributes."purchased-at"
            'configuration type name'   = $unmatchedImport."ITGObject".attributes."configuration-type-name"
            'configuration type kind'   = $unmatchedImport."ITGObject".attributes."configuration-type-kind"
            'manufacturer name'  		= $unmatchedImport."ITGObject".attributes."manufacturer-name"			
            # 'configuration status_name' = $unmatchedImport."ITGObject".attributes."configuration-status-name"
            'operating system name'     = $unmatchedImport."ITGObject".attributes."operating-system-name"
            'model name'                = $unmatchedImport."ITGObject".attributes."model-name"
            'contact name'              = $unmatchedImport."ITGObject".attributes."contact-name"
            'ITG Date Created'          = $unmatchedImport."ITGObject".attributes."created-at"	
            'ITG Date Last Updated'     = $unmatchedImport."ITGObject".attributes."updated-at"            	
            }
            $LocationAssetTagValue = Get-HuduLocationAssetTagValue -ITGLocationId $unmatchedImport."ITGObject".attributes.'location-id'
            if ($LocationAssetTagValue) {
                $AssetFields['location'] = $LocationAssetTagValue
            }
            $AssetFields
        }
    }

    $ConfigurationPrefix = $settings.ConPromptPrefix ?? $ConfigurationPrefix ?? ""
    $SplitConfigurations = [bool]($settings.SplitConfigurations ?? $false)
    $ConfigurationOption = if ($SplitConfigurations) { 2 } else { 1 }
    Write-Host "Using configuration import mode $ConfigurationOption from settings.SplitConfigurations=$SplitConfigurations." -ForegroundColor DarkGray

    # All Configurations to 1 Layout
    if ($ConfigurationOption -eq 1) {
	
	

        $ConfigImportSplat = @{
            AssetFieldsMap        = $ConfigAssetFieldsMap
            AssetLayoutFields     = $ConfigAssetLayoutFields
            ImportIcon            = $ConfigImportIcon
            ImportEnabled         = $ConfigImportEnabled
            HuduItemFilter        = $ConfigHuduItemFilter
            ImportAssetLayoutName = $ConfigImportAssetLayoutName
            ItemSelect            = $ConfigItemSelect
            MigrationName         = $ConfigMigrationName
            ITGImports            = $ITGConfigurations
        }

        $MatchedConfigurations = Import-Items @ConfigImportSplat


    } elseif ($ConfigurationOption -eq 2) {
        $ITGConfigTypes = $ITGConfigurations.attributes."configuration-type-name" | Select-Object -unique
        $MatchedConfigurations = New-Object System.Collections.ArrayList
        foreach ($ConfigType in $ITGConfigTypes) {

            Write-Host "Processing $ConfigType"

            $ParsedITGConfigs = @($ITGConfigurations | Where-Object { $_.attributes."configuration-type-name" -eq $ConfigType })
            if ($ParsedITGConfigs.Count -eq 0) {
                Write-Host "Skipping configuration layout '$($ConfigurationPrefix)$($ConfigType)' because it has no configurations in scope." -ForegroundColor Yellow
                continue
            }

            $ConfigMigrationName = "$($ConfigurationPrefix)$($ConfigType)"
            $ConfigImportAssetLayoutName = "$($ConfigurationPrefix)$($ConfigType)"
	
            $ConfigImportSplat = @{
                AssetFieldsMap        = $ConfigAssetFieldsMap
                AssetLayoutFields     = $ConfigAssetLayoutFields
                ImportIcon            = "$(find-fontawesomeicon -search "$ConfigType")"
                ImportEnabled         = $ConfigImportEnabled
                HuduItemFilter        = $ConfigHuduItemFilter
                ImportAssetLayoutName = $ConfigImportAssetLayoutName
                ItemSelect            = $ConfigItemSelect
                MigrationName         = $ConfigMigrationName
                ITGImports            = $ParsedITGConfigs
            }
	
            $ReturnedConfigurations = Import-Items @ConfigImportSplat

            if (($ReturnedConfigurations | measure-object).count -gt 1) {
                $MatchedConfigurations.addrange($ReturnedConfigurations)
            } else {
                $MatchedConfigurations.add($ReturnedConfigurations)
            }

        }

    } else {
        Write-Error "This should never have happened somehow you selected something other than 1 or 2."
        exit 1
    }

    # Save the results to resume from if needed
    $MatchedConfigurations | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\Configurations.json"
    $ConfigLabelTypeCache = @{}
    $ConfigurationLabelRequests = @()
    foreach ($configurationstatus in $( $($MatchedConfigurations | Where-Object { $null -ne $_.HuduObject -and -not ([string]::IsNullOrWhiteSpace([string]$_.itgobject.attributes.'configuration-status-name')) -and $null -ne $_.HuduObject.id }).itgobject.attributes.'configuration-status-name' | Select-Object -Unique)) {
        $configurationStatusColor = if ($configurationstatus -ilike "active*") { 'green' } elseif ($configurationstatus -ilike "inactive*") { 'red' } else { "$(Get-RandomHexColor)" }
        foreach ($ConfigLabel in $($MatchedConfigurations | Where-Object { $_.Itgobject.attributes.'configuration-status-name' -ieq $configurationstatus -and $null -ne $_.HuduObject -and $null -ne $_.HuduObject.id })) {
            $ConfigurationLabelRequests += [pscustomobject]@{
                LabelName  = $configurationstatus
                RecordType = 'Asset'
                RecordId   = $ConfigLabel.HuduObject.id
                RecordName = $ConfigLabel.Name
                Color      = $configurationStatusColor
            }
        }
    }
    if ($null -ne $ConfigurationLabelRequests -and $ConfigurationLabelRequests.Count -gt 0) {
        $ConfigurationLabelResults = Add-HuduMigrationLabels -Labels @($ConfigurationLabelRequests) -LabelTypeCache $ConfigLabelTypeCache -ThrottleLimit $MigrationParallelismLimit -UseFastLabelCommit $UseFastLabelCommit -CustomHeaders $HuduFastCommitHeaders
        $ConfigurationLabelResults | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\ConfigurationLabels.json"
    } else {
        Write-Host "No configuration labels to add, skipping labels for configs."; $ConfigurationLabelResults = @();
    }
    Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Configurations Migrated Continue?"  -DefaultResponse "continue to Contacts, please."

}
Start-PreloadedRelationDataJob -RelationType Configs -ItgObjects @($MatchedConfigurations) -ITGKey $ITGKey -ITGAPIEndpoint $ITGAPIEndpoint -MigrationLogs $MigrationLogs -ScriptRoot (Join-Path $PSScriptRoot 'Public') -Force:($ResumeFound -ne $true) | Out-Null


############################### Contacts ###############################
#Check for Location Resume
if ($ResumeFound -eq $true -and (Test-Path "$MigrationLogs\Contacts.json")) {
    Write-Host "Loading Previous Contacts Migration"
    $MatchedContacts = Get-Content "$MigrationLogs\Contacts.json" -raw | Out-String | ConvertFrom-Json -depth 100
} else {

    $null = Start-MigrationJob -Name "Contacts"

    Write-Host "Fetching Contacts from IT Glue" -ForegroundColor Green
    $ContactsSelect = { (Get-ITGlueContacts -page_size 1000 -page_number $i -include related_items).data }
    $ITGContacts = Import-ITGlueItems -ItemSelect $ContactsSelect
    $ITGContacts = $ITGContacts |select @{n='HuduCompanyId';e={ $ITGCompaniesHashTable["$($_.attributes.'organization-id')"].huduid}},*

    #($ITGContacts.attributes | sort-object -property name, "organization-name" -Unique)


    if ($ScopedMigration) {
        $OriginalContactsCount = $($ITGContacts.count)
        Write-Host "Setting contacts to those in scope..." -foregroundcolor Yellow               
        $ITGContacts          = $ITGContacts | Where-Object { $ScopedCompanyIds -contains $_.attributes.'organization-id' }
        Write-Host "Contacts scoped... $OriginalContactsCount => $($ITGContacts.count)"
    }

    $ConHuduItemFilter = { ($_.name -eq $itgimport.attributes.name -and $_.company_id -eq $itgimport.HuduCompanyId) }
    $ConImportEnabled = $ImportContacts
    $ConMigrationName = "Contacts"
    $ConAssetLayoutFields = New-MigrationLayoutFields -LayoutType Contacts

    $null = Add-HuduLocationAssetTagLayoutField -AssetLayoutFields ([ref]$ConAssetLayoutFields) -Position 5 -LayoutName $ConImportAssetLayoutName
    if ($settings.IncludeITGlueID -and $true -eq $settings.IncludeITGlueID){
        $ConAssetLayoutFields+=@{
            label        = 'ITGlue ID'
            field_type   = 'Text'
            show_in_list = 'false'
            position     = 502}
    }
    $ConAssetFieldsMap = {
        $ContactCommunicationFields = Get-HuduContactCommunicationFields -Attributes $unmatchedImport."ITGObject".attributes
        $AssetFields = @{
            'first name'   = $unmatchedImport."ITGObject".attributes."first-name"
            'last name'    = $unmatchedImport."ITGObject".attributes."last-name"
            'title'        = $unmatchedImport."ITGObject".attributes."title"
            'contact type' = $unmatchedImport."ITGObject".attributes."contact-type-name"
            'notes'        = $ContactCommunicationFields.notes
            'emails'       = $ContactCommunicationFields.emails
            'phones'       = $ContactCommunicationFields.phones
            'ITG Date Created'   = $unmatchedImport."ITGObject".attributes."created-at"
            'ITG Date Last Updated'   = $unmatchedImport."ITGObject".attributes."updated-at"        
        }
        if ($settings.IncludeITGlueID -and $true -eq $settings.IncludeITGlueID) {
            $AssetFields['ITGlue ID'] = $unmatchedImport."ITGObject".id
        }
        $LocationAssetTagValue = Get-HuduLocationAssetTagValue -ITGLocationId $unmatchedImport."ITGObject".attributes.'location-id'
        if ($LocationAssetTagValue) {
            $AssetFields['location'] = $LocationAssetTagValue
        }
        $AssetFields
    }

    $ConImportSplat = @{
        AssetFieldsMap        = $ConAssetFieldsMap
        AssetLayoutFields     = $ConAssetLayoutFields
        ImportIcon            = $ConImportIcon
        ImportEnabled         = $ConImportEnabled
        HuduItemFilter        = $ConHuduItemFilter
        ImportAssetLayoutName = $ConImportAssetLayoutName
        ItemSelect            = $ConItemSelect
        MigrationName         = $ConMigrationName
        ITGImports            = $ITGContacts

    }

    #Import Locations
    $MatchedContacts = Import-Items @ConImportSplat

    Write-Host "Contacts Complete"
    $MatchedContacts | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\Contacts.json"
    $ContactLabelTypeCache = @{}
    $ContactLabelRequests = foreach ($importantContact in $($MatchedContacts | Where-Object { $_.ITGObject.attributes.important -eq $true -and $null -ne $_.HuduObject -and $null -ne $_.HuduObject.id })) {
        [pscustomobject]@{
            LabelName  = "Important $ConImportAssetLayoutName"
            RecordType = 'Asset'
            RecordId   = $importantContact.HuduObject.id
            RecordName = $importantContact.Name
        }
    }
    if ($null -ne $ContactLabelRequests -and $ContactLabelRequests.Count -gt 0) {
        $ContactLabelResults = Add-HuduMigrationLabels -Labels @($ContactLabelRequests) -LabelTypeCache $ContactLabelTypeCache -ThrottleLimit $MigrationParallelismLimit -UseFastLabelCommit $UseFastLabelCommit -CustomHeaders $HuduFastCommitHeaders
        $ContactLabelResults | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\ContactLabels.json"
    } else {
        write-host "Skipping labels for contacts- none present."; $ContactLabelResults = @()
    }
    Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Contacts Migrated Continue?"  -DefaultResponse "continue to Flexible Asset Layouts, please."

}
Start-PreloadedRelationDataJob -RelationType Contacts -ItgObjects @($MatchedContacts) -ITGKey $ITGKey -ITGAPIEndpoint $ITGAPIEndpoint -MigrationLogs $MigrationLogs -ScriptRoot (Join-Path $PSScriptRoot 'Public') -Force:($ResumeFound -ne $true) | Out-Null


	
############################### Flexible Asset Layouts and Assets ###############################
#Check for Layouts Resume
if ($ResumeFound -eq $true -and (Test-Path "$MigrationLogs\AssetLayouts.json")) {
    Write-Host "Loading Previous Asset Layouts Migration"
    $MatchedLayouts = Get-Content "$MigrationLogs\AssetLayouts.json" -raw | Out-String | ConvertFrom-Json -depth 100
    $AllFields = Get-Content "$MigrationLogs\AssetLayoutsFields.json" -raw | Out-String | ConvertFrom-Json -depth 100
} else {
    $null = Start-MigrationJob -Name "Layouts"

    $ConfigImportAssetLayoutName = ($MatchedConfigurations.HuduObject | Select-Object name, asset_type | group-object -property asset_type | sort-object count -descending | Select-Object -first 1).name

    Write-Host "Fetching Flexible Asset Layouts from IT Glue" -ForegroundColor Green
    if ($PreflightFlexLayouts) {
        $FlexLayouts = $PreflightFlexLayouts
        Write-Host "Using IT Glue flexible asset layouts retrieved during pre-flight." -ForegroundColor DarkGray
    } else {
        $FlexLayoutSelect = { (Get-ITGlueFlexibleAssetTypes -page_size 1000 -page_number $i -include related_items).data }
        $FlexLayouts = Import-ITGlueItems -ItemSelect $FlexLayoutSelect
    }

    $HuduLayouts = if ($PreflightHuduLayouts) { $PreflightHuduLayouts } else { Get-HuduAssetLayouts }

    Write-Host "The script will now migrate IT Glue Flexible Asset Layouts to Hudu"
    Write-Host "Please select the option you would like"
    Write-Host "1) Move all Flexible Asset Layouts to Hudu"
    Write-Host "2) Determine on a layout by layout basis if you want to migrate"
    $ImportOption = Get-FlexLayoutImportMode

    $AllFields = [System.Collections.ArrayList]@()

    # Match to existing layouts
    $MatchedLayouts = foreach ($ITGLayout in $FlexLayouts) {
        if ($skipIntegratorLayouts -and $true -eq $skipIntegratorLayouts){
            if (Test-ITGlueIntegratorLayout -Name $ITGLayout.attributes.name) {
                Write-warning "Skipping Integrator Layout $($ITGLayout.attributes.name)"
                continue
            }
        }


        $HuduLayout = $HuduLayouts | Where-Object { $_.name -eq "$($FlexibleLayoutPrefix)$($ITGLayout.attributes.name)" }
		
        if ($HuduLayout) {
            [PSCustomObject]@{
                "Name"       = $ITGLayout.attributes.name
                "ITGID"      = $ITGLayout.id
                "HuduID"     = $HuduLayout.id
                "Matched"    = $true
                "HuduObject" = $HuduLayout
                "ITGObject"  = $ITGLayout
                "ITGAssets"  = ""
                "Imported"   = "Pre-Existing"
			
            }
        } else {
            [PSCustomObject]@{
                "Name"       = $ITGLayout.attributes.name
                "ITGID"      = $ITGLayout.id
                "HuduID"     = ""
                "Matched"    = $false
                "HuduObject" = ""
                "ITGObject"  = $ITGLayout
                "ITGAssets"  = ""
                "Imported"   = ""
            }
        }
    }



    Write-Host "Matched Flexible Layouts (Already exist so will not be migrated)"
    $MatchedLayouts | Sort-Object Name | Where-Object { $_.Matched -eq $true } | Select-Object Name | Format-Table

    Write-Host "Unmatched Flexible Layouts"
    $MatchedLayouts | Sort-Object Name | Where-Object { $_.Matched -eq $false } | Select-Object Name | Format-Table


    if ($ImportFlexibleAssetLayouts -eq $true) {
        $FlexAssetsByLayoutId = @{}

        foreach ($UnmatchedLayout in $MatchedLayouts | Where-Object { $_.Matched -eq $false }) {
            $LayoutCacheKey = [string]$UnmatchedLayout.ITGID
            if (-not $FlexAssetsByLayoutId.ContainsKey($LayoutCacheKey)) {
                Write-Host "Fetching Flexible Assets for $($UnmatchedLayout.Name) to determine whether the layout has assets in scope"
                $FlexAssetsSelect = { (Get-ITGlueFlexibleAssets -page_size 1000 -page_number $i -filter_flexible_asset_type_id $UnmatchedLayout.ITGID -include related_items).data }
                $FlexAssets = Import-ITGlueItems -ItemSelect $FlexAssetsSelect

                if ($ScopedMigration) {
                    $FlexAssets = @($FlexAssets | Where-Object {
                        $ScopedCompanyIds -contains $_.attributes.'organization-id'
                    })
                }

                $FlexAssetsByLayoutId[$LayoutCacheKey] = @($FlexAssets)
            }

            if (@($FlexAssetsByLayoutId[$LayoutCacheKey]).Count -eq 0) {
                Write-Host "Skipping layout '$($UnmatchedLayout.Name)' because it has no assets in scope." -ForegroundColor Yellow
                $UnmatchedLayout.ITGAssets = @()
                continue
            }

            if ($ImportOption -eq 2) {
                Confirm-Import -ImportObjectName "$($UnmatchedLayout.ITGObject.attributes.name)" -ImportObject $UnmatchedLayout -ImportSetting $ImportOption
            }
            $TempLayoutFields = New-MigrationLayoutFields -LayoutType FlexibleAssets

            $TargetLayoutName = "$($FlexibleLayoutPrefix)$($UnmatchedLayout.ITGObject.attributes.name)"
            # Defense-in-depth in case Hudu layout state changed after the pre-flight check.
            if ($(Get-HuduAssetLayouts | Where-Object { $_.name -ieq $TargetLayoutName })) {
                Write-Host "Flexible asset layout '$TargetLayoutName' now collides with an existing Hudu asset layout. Exiting instead of creating a renamed layout." -ForegroundColor Red
                exit 1
            }
            $NewLayout = New-HuduAssetLayout -name $TargetLayoutName -icon "$(Find-FontAwesomeIcon -search "$($UnmatchedLayout.ITGObject.attributes.name)")" -color "$($LayoutIconBackGroundColor)" -icon_color "$($LayoutIconForegroundColor)" -include_passwords $true -include_photos $true -include_comments $true -include_files $true -fields $TempLayoutFields

            $MatchedNewLayout = Get-HuduAssetLayouts -layoutid $NewLayout.asset_layout.id

            $UnmatchedLayout.HuduObject = $MatchedNewLayout
            $UnmatchedLayout.HuduID = $NewLayout.asset_layout.id
            $UnmatchedLayout.Imported = "Created-By-Script"
        }


        foreach ($UpdateLayout in $MatchedLayouts) {
            if ($skipIntegratorLayouts -and $true -eq $skipIntegratorLayouts){
                if (Test-ITGlueIntegratorLayout -Name $UpdateLayout.Name) {
                    Write-Host "Skipping Integrator Layout $($UpdateLayout.Name)" -ForegroundColor Yellow
                    continue
                }
            }

            Write-Host "Starting $($UpdateLayout.Name)" -ForegroundColor Green

            # Grab the fields for the layout
            Write-Host "Fetching Flexible Asset Fields from IT Glue"
            $FlexLayoutFieldsSelect = { (Get-ITGlueFlexibleAssetFields -page_size 1000 -page_number $i -flexible_asset_type_id $UpdateLayout.ITGID).data }
            $FlexLayoutFields = Import-ITGlueItems -ItemSelect $FlexLayoutFieldsSelect

				
            $LayoutCacheKey = [string]$UpdateLayout.ITGID
            if ($FlexAssetsByLayoutId.ContainsKey($LayoutCacheKey)) {
                $FlexAssets = @($FlexAssetsByLayoutId[$LayoutCacheKey])
            } else {
                # Grab all the Assets for the layout
                Write-Host "Fetching Flexible Assets from IT Glue (This may take a while)"
                $FlexAssetsSelect = { (Get-ITGlueFlexibleAssets -page_size 1000 -page_number $i -filter_flexible_asset_type_id $UpdateLayout.ITGID -include related_items).data }
                $FlexAssets = Import-ITGlueItems -ItemSelect $FlexAssetsSelect

                if ($ScopedMigration) {
                    $FlexAssets = @($FlexAssets | Where-Object {
                        $ScopedCompanyIds -contains $_.attributes.'organization-id'
                    })
                }

                $FlexAssetsByLayoutId[$LayoutCacheKey] = @($FlexAssets)
            }

            if (@($FlexAssets).Count -eq 0) {
                Write-Host "Skipping layout '$($UpdateLayout.Name)' because it has no assets in scope." -ForegroundColor Yellow
                $UpdateLayout.ITGAssets = @()
                continue
            }
            $fullyPopulated = if ($FlexLayoutFields -and $FlexLayoutFields.count -gt 1 -and $FlexAssets -and $FlexAssets.count -gt 1) {Get-ITGFieldPopulated -FlexLayoutFields $FlexLayoutFields -FlexAssets $FlexAssets} else {@{}}

            $UpdateLayoutFields = foreach ($ITGField in $FlexLayoutFields) {
                $ITGFieldRequired = [bool]$ITGField.Attributes.required
                if ($ITGField.attributes.kind -eq "Tag"){
                    $requiredForHudu = $false
                } else {
                    $requiredForHudu = $ITGFieldRequired -and ($($fullyPopulated[$ITGField.Attributes.name] ?? $false) -eq $true)
                }
                $LayoutField = @{
                    label        = $ITGField.Attributes.name
                    show_in_list = $ITGField.Attributes."show-in-list"
                    position     = $ITGField.Attributes.order
                    required     = $requiredForHudu
                    hint         = $ITGField.Attributes.hint
                }

                $supported = $true

                $numberMapping = $null
		
                switch ($ITGField.Attributes.kind) {
                    "Checkbox" {
                        $LayoutField.add("field_type", "CheckBox")
                    }
                    "Date" {
                        $LayoutField.add("field_type", "Date")
                        $LayoutField.add("expiration", $($ITGField.Attributes.expiration))
                    }
                    "Header" {
                        $LayoutField.add("field_type", "Heading")
                    }
                    { $_ -in @('Number', 'Percent', 'Currency') } {
                        $numberMapping = Get-HuduNumberFieldMapping -SourceField $ITGField -CurrentVersion $CurrentVersion -ITGAPIEndpoint $ITGAPIEndpoint
                        if ($numberMapping.MappingSource -eq 'LabelHeuristic' -or $numberMapping.CurrencyCandidate) {
                            Write-Host "Numeric mapping '$($ITGField.Attributes.name)' (ITGlue field $($ITGField.id)): $($numberMapping.MappingReason)" -ForegroundColor Yellow
                        }
                        foreach ($key in $numberMapping.LayoutAttributes.Keys) { $LayoutField[$key] = $numberMapping.LayoutAttributes[$key] }
                    }
                    "Select" {
                        $ListName = "$($UpdateLayout.HuduObject.Name)-$($ITGField.Attributes.name)"
                        $ListItems = Get-NormalizedDropdownOptions -OptionsRaw "$($ITGField.Attributes.'default-value')"
                        $fieldKey = $ITGField.Attributes.'name-key'
                        # if there are other values than the list items ITG advertises, collect those for listselect as well.
                        if ($null -ne $FlexAssets -and $FlexAssets.count -gt 0) {
                            $ListItems = @(
                                $ListItems
                                Get-ITGFieldUniqueValues -FlexAssets $FlexAssets -FieldKey $fieldKey
                            ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object { $_.ToLowerInvariant().Trim() } -Unique                                                    
                        }
                        $ListObject = $($(Get-HuduLists -name $ListName | Select-Object -First 1) ?? $(New-HuduList -Items $ListItems -Name "$(Get-UniqueListName -BaseName $ListName -allowReuse $false)"))
                        $LayoutField.add("list_id", $ListObject.Id)
                        $LayoutField.add("field_type", "ListSelect")
                    }
                    "Text" {
                        $LayoutField.add("field_type", "Text")
                    }
                    "Textbox" {
                        $LayoutField.add("field_type", "RichText")
                    }
                    "Upload" {
                        Write-Host "Upload fields are handled by an external script. $($ITGField.Attributes.name) in $($UpdateLayout.name)! Add-HuduAttachmentsViaAPI.ps1 will run after main migration to accomdate this."
                        $supported = $false
                    }
                    "Tag" {
                        switch (($ITGField.Attributes."tag-type").split(":")[0]) {
                            "AccountsUsers" { Write-Host "Tags to Account Users are not supported $($ITGField.Attributes.name) in $($UpdateLayout.name) will need to be manually migrated, Sorry!" ; $supported = $false }
                            "Checklists" { 
                                Write-Host "Tags to Checklists are computed later, if migrating checklists is enabled."; $supported = $false 
                            }
                            "ChecklistTemplates" { Write-Host "Tags to Checklists Templates are computed later, if migrating checklists is enabled"; $supported = $false }
                            "Contacts" {
                                $ContactLayout = Get-HuduAssetLayouts -name $ConImportAssetLayoutName
                                $supported = Add-HuduAssetTagLayoutField -LayoutField $LayoutField -LinkableLayout $ContactLayout -FieldName $ITGField.Attributes.name -LayoutName $UpdateLayout.name
                            }
                            "Configurations" {
                                $ConfigLayout = Get-HuduAssetLayouts -name $ConfigImportAssetLayoutName
                                $supported = Add-HuduAssetTagLayoutField -LayoutField $LayoutField -LinkableLayout $ConfigLayout -FieldName $ITGField.Attributes.name -LayoutName $UpdateLayout.name
                            }
                            "Documents" { Write-Host "Tags to Documents are computed later, if migrating documents is enabled"; $supported = $false } 
                            "Domains" { Write-Host "Tags to websites are computed later, if migrating websites is enabled"; $supported = $false }
                            "Passwords" { Write-Host "Tags to Passwords are computed later, if migrating passwords is enabled"; $supported = $false }
                            "Locations" {
                                $LocationLayout = Get-HuduAssetLayouts -name $LocImportAssetLayoutName
                                $supported = Add-HuduAssetTagLayoutField -LayoutField $LayoutField -LinkableLayout $LocationLayout -FieldName $ITGField.Attributes.name -LayoutName $UpdateLayout.name
                            }
                            "Organizations" { Write-Host "Tags to Companies are computed later."; $supported = $false }
                            "SslCertificates" { Write-Host "Tags to SSL Certificates are not supported $($ITGField.Attributes.name) in $($UpdateLayout.name) will need to be manually migrated, Sorry!"; $supported = $false }
                            "Tickets" { Write-Host "Tags to Tickets are not supported $($ITGField.Attributes.name) in $($UpdateLayout.name) will need to be manually migrated, Sorry!"; $supported = $false }
                            "FlexibleAssetType" {	
                                $MatchedLayoutID = ($MatchedLayouts | Where-Object { $_.ITGID -eq ($ITGField.Attributes."tag-type").split(" ")[1] }).HuduID
                                $supported = Add-HuduAssetTagLayoutField -LayoutField $LayoutField -LinkableLayout ([pscustomobject]@{ ID = $MatchedLayoutID }) -FieldName $ITGField.Attributes.name -LayoutName $UpdateLayout.name
                            }
                        }
                    }
                    "Password" {
                        $LayoutField.add("field_type", "Password")
                    }
                }


                #Populate Global Field List
                if ($ITGField.Attributes.kind -eq "Tag") {
                    $SubKind = ($ITGField.Attributes."tag-type").split(":")[0]
                } else {
                    $SubKind = ""
                }

                $FieldDetails = [PSCustomObject]@{
                    LayoutName      = $UpdateLayout.Name
                    FieldName       = $ITGField.Attributes.name
                    ITGFieldID      = $ITGField.id
                    ITGFieldDefinition = $ITGField
                    FieldType       = $ITGField.Attributes.kind
                    FieldSubType    = $SubKind
                    HuduLayoutID    = $UpdateLayout.HuduID
                    IGLayoutID      = $UpdateLayout.ITGID
                    ITGParsedName   = $ITGField.Attributes."name-key"
                    HuduParsedName  = ($ITGField.Attributes.name -replace " ", "_").ToLower()
                    Supported       = $supported
                    HuduLayoutField = $LayoutField
                    SourceNumberType = Get-HuduNumberProperty $numberMapping 'SourceNumberType'
                    SourceDecimals   = Get-HuduNumberProperty $numberMapping 'SourceDecimals'
                    CurrencyDecimalPlaces = Get-HuduNumberProperty $numberMapping 'CurrencyDecimalPlaces'
                    NumberMappingSource = Get-HuduNumberProperty $numberMapping 'MappingSource'
                    NumberMappingReason = Get-HuduNumberProperty $numberMapping 'MappingReason'
                    CurrencyCandidate = Get-HuduNumberProperty $numberMapping 'CurrencyCandidate'
                }
                $null = $AllFields.add($FieldDetails)


                if ($supported -eq $true) {
                    $LayoutField
                }

            }

            $null = Set-HuduAssetLayout -id $UpdateLayout.HuduID  -name $UpdateLayout.HuduObject.Name -icon $UpdateLayout.HuduObject.icon -color $UpdateLayout.HuduObject.color -icon_color $UpdateLayout.HuduObject.icon_color -include_passwords $true -include_photos $true -include_comments $true -include_files $true -fields @($UpdateLayoutFields)
            $UpdatedLayout = Get-HuduAssetLayouts -layoutid $UpdateLayout.HuduID
            Confirm-HuduNumberLayoutMapping -Fields @($AllFields | Where-Object IGLayoutID -eq $UpdateLayout.ITGID) -SavedLayout $UpdatedLayout -CurrentVersion $CurrentVersion
            Write-Host "Finished $($UpdateLayout.HuduObject.Name)"
            $UpdateLayout.HuduObject = $UpdatedLayout
            $UpdateLayout.ITGAssets = $FlexAssets
            $UpdateLayout.Matched = $true
        }
    }

    $AllFields | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\AssetLayoutsFields.json"
    $MatchedLayouts | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\AssetLayouts.json"
    Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Layouts Migrated Continue?"  -DefaultResponse "continue to Flexible Assets, please."

}

############################### Flexible Assets ###############################
#Check for Assets Resume
$UploadFieldsArePresent = $false
if ($ResumeFound -eq $true -and (Test-Path "$MigrationLogs\Assets.json")) {
    Write-Host "Loading Previous Asset Migration"
    $MatchedAssets = Get-Content "$MigrationLogs\Assets.json" -raw | Out-String | ConvertFrom-Json -depth 100
    $MatchedAssetPasswords = Get-Content "$MigrationLogs\AssetPasswords.json" -raw | Out-String | ConvertFrom-Json -depth 100
    $RelationsToCreate = [System.Collections.ArrayList](Get-Content "$MigrationLogs\RelationsToCreate.json" -raw | Out-String | ConvertFrom-Json -depth 100)
    $ManualActions = [System.Collections.ArrayList](Get-Content "$MigrationLogs\ManualActions.json" -raw | Out-String | ConvertFrom-Json -depth 100)
} else {
    $null = Start-MigrationJob -Name "Assets"

    # Load raw passwords for embedded fields and future use
    $ITGPasswordsRaw = Import-CSV -Path "$ITGlueExportPath\passwords.csv"
    
    if ($ImportFlexibleAssets -eq $true) {
        $RelationsToCreate = [System.Collections.ArrayList]@()
        $MatchedAssets = [System.Collections.ArrayList]@()
        $MatchedAssetPasswords = [System.Collections.ArrayList]@()

        #We need to do a first pass creating empty assets with just the ITG migrated data. This builds an array we need to use to lookup relations when populating the entire assets
        
        #limit scope for matched layouts.
        if ($ScopedMigration) {
            $OriginalLayoutsCount = $($MatchedLayouts.count)
            Write-Host "Setting layouts to those in scope..." -foregroundcolor Yellow               
            $MatchedLayouts = Filter-ScopedAssets -Layouts $MatchedLayouts -ScopedCompanyIds $ScopedCompanyIds
            Write-Host "Layouts scoped... $OriginalLayoutsCount => $($MatchedLayouts.count)"
        }

        if ($UseFastAssetCommit -and -not (Get-Command -Name Invoke-FastHuduAssetCommit -ErrorAction SilentlyContinue)) {
            $UseFastAssetCommit = $false
        }

        $AssetCreateRequests = [System.Collections.ArrayList]@()
        $assetCreateIndex = 0

        Foreach ($Layout in $MatchedLayouts) {
            if ([string]::IsNullOrWhiteSpace([string]$Layout.HuduID) -or @($Layout.ITGAssets).Count -eq 0) {
                Write-Host "Skipping base asset creation for $($Layout.Name) because the layout was not created or has no assets in scope." -ForegroundColor Yellow
                continue
            }

            Write-Host "Preparing base assets for $($layout.name)"
            foreach ($ITGAsset in $Layout.ITGAssets) {
                # Match Company
                $HuduCompanyID = ($MatchedCompanies | Where-Object { $_.ITGID -eq $ITGAsset.attributes.'organization-id' } | Select-Object -First 1).HuduID

                $AssetFields = @{ 
                    'Imported From ITGlue' = Get-Date -Format "o"
                    'ITGlue URL' = $ITGAsset.attributes.'resource-url'
                    'ITGlue ID' = $ITGAsset.id
                    'ITG Date Created' = $(Get-CoercedDate $ITGAsset.attributes.'created-at')
                    'ITG Date Last Updated' = $(Get-CoercedDate $ITGAsset.attributes.'updated-at')                    
                }
			
                $null = $AssetCreateRequests.Add([pscustomobject]@{
                    Index         = $assetCreateIndex
                    Name          = $ITGAsset.attributes.name
                    CompanyId     = $HuduCompanyID
                    AssetLayoutId = $Layout.HuduObject.id
                    Fields        = @($AssetFields)
                    ITGAsset      = $ITGAsset
                })
                $assetCreateIndex++
            }
        }

        $AssetCreateResults = if ($AssetCreateRequests.Count -gt 0 -and $UseFastAssetCommit) {
            $fastAssetCommitParams = @{
                AssetRequests = @($AssetCreateRequests)
                Operation     = 'Create'
                ThrottleLimit = $MigrationParallelismLimit
            }
            if ($HuduFastCommitHeaders -and $HuduFastCommitHeaders.Count -gt 0) {
                $fastAssetCommitParams.CustomHeaders = $HuduFastCommitHeaders
            }
            Invoke-FastHuduAssetCommit @fastAssetCommitParams
        } else {
            foreach ($assetCreateRequest in @($AssetCreateRequests)) {
                $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $NewHuduAsset = (New-HuduAsset -name $assetCreateRequest.Name -company_id $assetCreateRequest.CompanyId -asset_layout_id $assetCreateRequest.AssetLayoutId -fields $assetCreateRequest.Fields).asset
                    $stopwatch.Stop()
                    [pscustomobject]@{
                        Status         = if ($NewHuduAsset) { 'created' } else { 'failed' }
                        Operation      = 'Create'
                        Index          = $assetCreateRequest.Index
                        AssetId        = $NewHuduAsset.id
                        AssetName      = $assetCreateRequest.Name
                        CompanyId      = $assetCreateRequest.CompanyId
                        Asset          = $NewHuduAsset
                        SourceRequest  = $assetCreateRequest
                        Attempts       = 1
                        SleptSeconds   = 0
                        ElapsedSeconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                        StatusCode     = $null
                        Error          = $null
                    }
                } catch {
                    $stopwatch.Stop()
                    [pscustomobject]@{
                        Status         = 'failed'
                        Operation      = 'Create'
                        Index          = $assetCreateRequest.Index
                        AssetId        = $null
                        AssetName      = $assetCreateRequest.Name
                        CompanyId      = $assetCreateRequest.CompanyId
                        Asset          = $null
                        SourceRequest  = $assetCreateRequest
                        Attempts       = 1
                        SleptSeconds   = 0
                        ElapsedSeconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                        StatusCode     = $null
                        Error          = $_.Exception.Message
                    }
                }
            }
        }

        $AssetCreateRequestsByIndex = @{}
        foreach ($assetCreateRequest in @($AssetCreateRequests)) {
            $AssetCreateRequestsByIndex[[int]$assetCreateRequest.Index] = $assetCreateRequest
        }

        foreach ($assetCreateResult in @($AssetCreateResults | Sort-Object Index)) {
            $assetCreateRequest = $AssetCreateRequestsByIndex[[int]$assetCreateResult.Index]
            if ($assetCreateResult.Status -eq 'created' -and $assetCreateResult.Asset) {
                $NewHuduAsset = $assetCreateResult.Asset
                $AssetDetails = [PSCustomObject]@{
                    "Name"       = $assetCreateRequest.ITGAsset.attributes.name
                    "ITGID"      = $assetCreateRequest.ITGAsset.id
                    "HuduID"     = $NewHuduAsset.Id
                    "Matched"    = $false
                    "HuduObject" = $NewHuduAsset
                    "ITGObject"  = $assetCreateRequest.ITGAsset
                    "Imported"   = "First Pass"
                }
                $null = $MatchedAssets.add($AssetDetails)
            } else {
                Write-Host "Failed to create base asset $($assetCreateResult.AssetName): $($assetCreateResult.Error)" -ForegroundColor Red
            }
        }

        $assetCreateSucceeded = @($AssetCreateResults | Where-Object { $_.Status -eq 'created' -and $_.Asset }).Count
        $assetCreateFailed = @($AssetCreateResults | Where-Object { $_.Status -ne 'created' -or -not $_.Asset }).Count
        Write-Host "Flexible asset base create commits complete: $assetCreateSucceeded/$($AssetCreateRequests.Count) created, $assetCreateFailed failed." -ForegroundColor Cyan
        if ($assetCreateFailed -gt 0) {
            Write-Host "Flexible asset base creation had $assetCreateFailed failed commit(s). Review AssetCreateCommitResults.json before trusting this section as complete." -ForegroundColor Red
        }

        $AssetCreateResults | ConvertTo-Json -depth 75 | Out-File "$MigrationLogs\AssetCreateCommitResults.json"
        #We now need to loop through all Assets again updating the assets to their final version
        
        $AssetUpdateRequests = [System.Collections.ArrayList]@()
        $AssetPreparationSourcesByIndex = @{}
        $assetUpdateIndex = 0

        $AssetPreparationInputs = foreach ($UpdateAsset in $MatchedAssets) {
            $AssetPreparationSourcesByIndex[$assetUpdateIndex] = $UpdateAsset
            [pscustomobject]@{
                PreparationIndex = $assetUpdateIndex
                Name             = $UpdateAsset.Name
                HuduID           = $UpdateAsset.HuduID
                ITGID            = $UpdateAsset.ITGID
                HuduObject       = $UpdateAsset.HuduObject
                ITGObject        = $UpdateAsset.ITGObject
                Imported         = $UpdateAsset.Imported
            }
            $assetUpdateIndex++
        }

        $AssetPreparationResults = if ($AssetPreparationInputs.Count -gt 0) {
            Invoke-FastFlexibleAssetFieldPreparation `
                -Assets @($AssetPreparationInputs) `
                -AllFields @($AllFields) `
                -MatchedContacts @($MatchedContacts) `
                -MatchedConfigurations @($MatchedConfigurations) `
                -MatchedWebsites @($MatchedWebsites) `
                -MatchedLocations @($MatchedLocations) `
                -MatchedAssets @($MatchedAssets) `
                -ITGPasswordsRaw @($ITGPasswordsRaw) `
                -ITGKey $ITGKey `
                -ITGAPIEndpoint $ITGAPIEndpoint `
                -CurrentVersion $CurrentVersion `
                -ImportDomains ([bool]$ImportDomains) `
                -ThrottleLimit $MigrationParallelismLimit
        } else {
            @()
        }

        $HuduRelationsToCreate = [System.Collections.ArrayList]@()
        foreach ($assetPreparationResult in @($AssetPreparationResults | Sort-Object Index)) {
            foreach ($message in @($assetPreparationResult.Messages)) {
                $messageColor = if ($message -match '^(Warning|Skipping|Tags to .*not supported|Error)') { 'Yellow' } else { 'White' }
                Write-Host $message -ForegroundColor $messageColor
            }

            if ($assetPreparationResult.Status -eq 'prepared' -and $assetPreparationResult.AssetUpdateRequest) {
                $assetUpdateRequest = $assetPreparationResult.AssetUpdateRequest
                $assetUpdateRequest.SourceAsset = $AssetPreparationSourcesByIndex[[int]$assetPreparationResult.Index]
                $null = $AssetUpdateRequests.Add($assetUpdateRequest)
            } else {
                $UpdateAsset = $AssetPreparationSourcesByIndex[[int]$assetPreparationResult.Index]
                if ($UpdateAsset) {
                    $UpdateAsset.Imported = 'Preparation-Failed'
                    Write-Host "Failed to prepare $($UpdateAsset.Name): $($assetPreparationResult.Error)" -ForegroundColor Red
                } else {
                    Write-Host "Failed to prepare flexible asset at index $($assetPreparationResult.Index): $($assetPreparationResult.Error)" -ForegroundColor Red
                }
            }

            foreach ($relationToCreate in @($assetPreparationResult.RelationsToCreate)) {
                $null = $RelationsToCreate.Add($relationToCreate)
            }
            foreach ($huduRelationToCreate in @($assetPreparationResult.HuduRelationsToCreate)) {
                $null = $HuduRelationsToCreate.Add($huduRelationToCreate)
            }
            foreach ($manualAction in @($assetPreparationResult.ManualActions)) {
                $null = $ManualActions.Add($manualAction)
            }
            foreach ($matchedAssetPassword in @($assetPreparationResult.MatchedAssetPasswords)) {
                $null = $MatchedAssetPasswords.Add($matchedAssetPassword)
            }
            if ($assetPreparationResult.UploadFieldsArePresent) {
                $UploadFieldsArePresent = $true
            }
        }

        $assetPreparationSucceeded = @($AssetPreparationResults | Where-Object { $_.Status -eq 'prepared' -and $_.AssetUpdateRequest }).Count
        $assetPreparationFailed = @($AssetPreparationResults | Where-Object { $_.Status -ne 'prepared' -or -not $_.AssetUpdateRequest }).Count
        Write-Host "Flexible asset field preparation complete: $assetPreparationSucceeded/$($AssetPreparationInputs.Count) prepared, $assetPreparationFailed failed." -ForegroundColor Cyan
        if ($assetPreparationFailed -gt 0) {
            Write-Host "Flexible asset field preparation had $assetPreparationFailed failed item(s). Review AssetPreparationResults.json before trusting this section as complete." -ForegroundColor Red
        }

        $AssetPreparationResults | ConvertTo-Json -depth 75 | Out-File "$MigrationLogs\AssetPreparationResults.json"

        if ($UseFastRelationCommit -and -not (Get-Command -Name Invoke-FastHuduRelationCommit -ErrorAction SilentlyContinue)) {
            $UseFastRelationCommit = $false
        }

        $HuduRelationCommitResults = if ($HuduRelationsToCreate.Count -gt 0 -and $UseFastRelationCommit) {
            $fastRelationCommitParams = @{
                Relations     = @($HuduRelationsToCreate)
                ThrottleLimit = $MigrationParallelismLimit
            }
            if ($HuduFastCommitHeaders -and $HuduFastCommitHeaders.Count -gt 0) {
                $fastRelationCommitParams.CustomHeaders = $HuduFastCommitHeaders
            }
            Invoke-FastHuduRelationCommit @fastRelationCommitParams
        } elseif ($HuduRelationsToCreate.Count -gt 0) {
            foreach ($huduRelationToCreate in @($HuduRelationsToCreate)) {
                $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $WebsiteRelation = New-HuduRelation `
                        -FromableType $huduRelationToCreate.FromableType `
                        -ToableType $huduRelationToCreate.ToableType `
                        -FromableID $huduRelationToCreate.FromableID `
                        -ToableID $huduRelationToCreate.ToableID
                    $stopwatch.Stop()
                    [pscustomobject]@{
                        Status         = if ($WebsiteRelation) { 'created' } else { 'failed' }
                        Relation       = ($WebsiteRelation.relation ?? $WebsiteRelation)
                        SourceRelation = $huduRelationToCreate
                        Attempts       = 1
                        SleptSeconds   = 0
                        ElapsedSeconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                        StatusCode     = $null
                        Error          = $null
                    }
                } catch {
                    $stopwatch.Stop()
                    [pscustomobject]@{
                        Status         = 'failed'
                        Relation       = $null
                        SourceRelation = $huduRelationToCreate
                        Attempts       = 1
                        SleptSeconds   = 0
                        ElapsedSeconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                        StatusCode     = $null
                        Error          = $_.Exception.Message
                    }
                }
            }
        } else {
            @()
        }

        if ($HuduRelationsToCreate.Count -gt 0) {
            $huduRelationCreated = @($HuduRelationCommitResults | Where-Object { $_.Status -eq 'created' -and $_.Relation }).Count
            $huduRelationFailed = @($HuduRelationCommitResults | Where-Object { $_.Status -ne 'created' -or -not $_.Relation }).Count
            Write-Host "Flexible asset website relation commits complete: $huduRelationCreated/$($HuduRelationsToCreate.Count) created, $huduRelationFailed failed." -ForegroundColor Cyan
            if ($huduRelationFailed -gt 0) {
                Write-Host "Flexible asset website relation creation had $huduRelationFailed failed commit(s). Review AssetWebsiteRelationCommitResults.json before trusting this section as complete." -ForegroundColor Red
            }
        }
        $HuduRelationCommitResults | ConvertTo-Json -depth 75 | Out-File "$MigrationLogs\AssetWebsiteRelationCommitResults.json"

        $AssetUpdateResults = if ($AssetUpdateRequests.Count -gt 0 -and $UseFastAssetCommit) {
            $fastAssetCommitParams = @{
                AssetRequests = @($AssetUpdateRequests)
                Operation     = 'Update'
                ThrottleLimit = $MigrationParallelismLimit
            }
            if ($HuduFastCommitHeaders -and $HuduFastCommitHeaders.Count -gt 0) {
                $fastAssetCommitParams.CustomHeaders = $HuduFastCommitHeaders
            }
            Invoke-FastHuduAssetCommit @fastAssetCommitParams
        } else {
            foreach ($assetUpdateRequest in @($AssetUpdateRequests)) {
                $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
                try {
                    $UpdatedHuduAsset = (Set-HuduAsset -asset_id $assetUpdateRequest.AssetId -name $assetUpdateRequest.Name -company_id $assetUpdateRequest.CompanyId -asset_layout_id $assetUpdateRequest.AssetLayoutId -fields $assetUpdateRequest.Fields -ErrorAction Stop).asset
                    $stopwatch.Stop()
                    [pscustomobject]@{
                        Status         = if ($UpdatedHuduAsset) { 'updated' } else { 'failed' }
                        Operation      = 'Update'
                        Index          = $assetUpdateRequest.Index
                        AssetId        = $assetUpdateRequest.AssetId
                        AssetName      = $assetUpdateRequest.Name
                        CompanyId      = $assetUpdateRequest.CompanyId
                        Asset          = $UpdatedHuduAsset
                        SourceRequest  = $assetUpdateRequest
                        Attempts       = 1
                        SleptSeconds   = 0
                        ElapsedSeconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                        StatusCode     = $null
                        Error          = $null
                    }
                } catch {
                    $stopwatch.Stop()
                    [pscustomobject]@{
                        Status         = 'failed'
                        Operation      = 'Update'
                        Index          = $assetUpdateRequest.Index
                        AssetId        = $assetUpdateRequest.AssetId
                        AssetName      = $assetUpdateRequest.Name
                        CompanyId      = $assetUpdateRequest.CompanyId
                        Asset          = $null
                        SourceRequest  = $assetUpdateRequest
                        Attempts       = 1
                        SleptSeconds   = 0
                        ElapsedSeconds = [math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
                        StatusCode     = $null
                        Error          = $_.Exception.Message
                    }
                }
            }
        }

        $AssetUpdateRequestsByIndex = @{}
        foreach ($assetUpdateRequest in @($AssetUpdateRequests)) {
            $AssetUpdateRequestsByIndex[[int]$assetUpdateRequest.Index] = $assetUpdateRequest
        }

        foreach ($assetUpdateResult in @($AssetUpdateResults | Sort-Object Index)) {
            $assetUpdateRequest = $AssetUpdateRequestsByIndex[[int]$assetUpdateResult.Index]
            $UpdateAsset = $assetUpdateRequest.SourceAsset
            if ($assetUpdateResult.Status -eq 'updated' -and $assetUpdateResult.Asset) {
                $UpdateAsset.HuduObject = $assetUpdateResult.Asset
                $UpdateAsset.Imported = "Created-By-Script"
            } else {
                $UpdateAsset.Imported = "Update-Failed"
                Write-Host "Failed to populate $($UpdateAsset.Name): $($assetUpdateResult.Error)" -ForegroundColor Red
            }
        }

        $assetUpdateSucceeded = @($AssetUpdateResults | Where-Object { $_.Status -eq 'updated' -and $_.Asset }).Count
        $assetUpdateFailed = @($AssetUpdateResults | Where-Object { $_.Status -ne 'updated' -or -not $_.Asset }).Count
        Write-Host "Flexible asset content update commits complete: $assetUpdateSucceeded/$($AssetUpdateRequests.Count) updated, $assetUpdateFailed failed." -ForegroundColor Cyan
        if ($assetUpdateFailed -gt 0) {
            Write-Host "Flexible asset content population had $assetUpdateFailed failed commit(s). Saved update payloads will be retried during wrap-up; remaining failures will be added to manual actions." -ForegroundColor Yellow
        }

        $AssetUpdateResults | ConvertTo-Json -depth 75 | Out-File "$MigrationLogs\AssetContentCommitResults.json"
        if ($true -eq $UploadFieldsArePresent){
            Write-Host "One or more Upload fields were present on the assets, they will be processed during wrap-up" -ForegroundColor Yellow
        }


        $MatchedAssets | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\Assets.json"
        $MatchedAssetPasswords | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\AssetPasswords.json"
        $ManualActions | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\ManualActions.json"
        $RelationsToCreate | ConvertTo-Json -Depth 20 | Out-File "$MigrationLogs\RelationsToCreate.json"
        Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Assets Migrated Continue?" -DefaultResponse "continue to Documents/Articles, please."
    }
}
Start-PreloadedRelationDataJob -RelationType Assets -ItgObjects @($MatchedAssets) -ITGKey $ITGKey -ITGAPIEndpoint $ITGAPIEndpoint -MigrationLogs $MigrationLogs -ScriptRoot (Join-Path $PSScriptRoot 'Public') -Force:($ResumeFound -ne $true) | Out-Null


############################### Documents / Articles ###############################

#Check for Article Resume
if ($ResumeFound -eq $true -and (Test-Path "$MigrationLogs\ArticleBase.json")) {
    Write-Host "Loading Article Migration"
    $MatchedArticles = Get-Content "$MigrationLogs\ArticleBase.json" -raw | Out-String | ConvertFrom-Json -depth 100
} else {
    $null = Start-MigrationJob -Name "Articles"

    if ($ImportArticles -eq $true) {

        if (-not $PlaceInternalDocsInInternalCompany -and $GlobalKBFolder -in ('y','yes','ye')) {
            if (-not ($GlobalKBFolder = Get-HuduFolders -name $InternalCompany)) {
                $GlobalKBFolder = (New-HuduFolder -Name $InternalCompany).folder
            }
        } 
	else {
 	 $GlobalKBFolder = $null
   	}


    $ITGDocuments = Import-CSV -Path (Join-Path -path $ITGlueExportPath -ChildPath "documents.csv")
    [string]$ITGDocumentsPath = Join-Path -path $ITGlueExportPath -ChildPath "Documents"

    $files = Get-ChildItem -Path $ITGDocumentsPath -recurse
    $articleStubProgressId = 31
    $articleStubTotal = @($ITGDocuments).Count
    $articleStubIndex = 0
    $MatchedArticles = try {
        foreach ($doc in $ITGDocuments) {
            $articleStubIndex++
            if ($articleStubTotal -gt 0) {
                $articleStubPercent = [math]::Min(99, [math]::Floor(($articleStubIndex / $articleStubTotal) * 100))
                Write-Progress -Id $articleStubProgressId -Activity "Creating article stubs" -Status "Document $articleStubIndex of $articleStubTotal`: $($doc.name)" -PercentComplete $articleStubPercent
            }

            $article = Start-ArticleStubs `
                -Document $doc -Files $files `
                -ITGDocumentsPath $ITGDocumentsPath -MatchedCompanies $MatchedCompanies `
                -GlobalKBFolder $GlobalKBFolder `
                -IncludeIgnoredFirstArticleDirectory:$($IncludeIgnoredFirstArticleDirectory ?? $false) `
                -PlaceInternalDocsInInternalCompany:$($PlaceInternalDocsInInternalCompany ?? $false)

            if ($article) { $article }
        }
    } finally {
        Write-Progress -Id $articleStubProgressId -Activity "Creating article stubs" -Completed
    }

    
    $MatchedArticles | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\ArticleBase.json"
    Start-PreloadedRelationDataJob -RelationType Articles -ItgObjects @($MatchedArticles) -ITGKey $ITGKey -ITGAPIEndpoint $ITGAPIEndpoint -MigrationLogs $MigrationLogs -ScriptRoot (Join-Path $PSScriptRoot 'Public') -Force:($ResumeFound -ne $true) | Out-Null
    $ManualActions | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\ManualActions.json"
    Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Stub Articles Created Continue?"  -DefaultResponse "continue to Document/Article Bodies, please."
    }

}
Start-PreloadedRelationDataJob -RelationType Articles -ItgObjects @($MatchedArticles) -ITGKey $ITGKey -ITGAPIEndpoint $ITGAPIEndpoint -MigrationLogs $MigrationLogs -ScriptRoot (Join-Path $PSScriptRoot 'Public') -Force:($ResumeFound -ne $true) | Out-Null

############################### Documents / Articles Bodies ###############################

#Check for Articles Resume
$articleContentResumeFound = $ResumeFound -eq $true -and (Test-Path "$MigrationLogs\Articles.json")
if ($articleContentResumeFound) {
    Write-Host "Loading Article Content Migration"
    $MatchedArticles = Get-Content "$MigrationLogs\Articles.json" -raw | Out-String | ConvertFrom-Json -depth 100
}

# A snapshot can contain stubs whose body preparation failed or never ran.
# Keep valid local HTML and retry only missing/empty caches when resuming.
$articleBodyCandidates = @($MatchedArticles | Where-Object { $_ })
if ($articleContentResumeFound) {
    $articleBodyCandidates = @($articleBodyCandidates | Where-Object {
        $cachedArticleFile = if (-not [string]::IsNullOrWhiteSpace([string]$_.LocalContentPath)) {
            Get-Item -LiteralPath $_.LocalContentPath -ErrorAction SilentlyContinue
        }
        -not ($cachedArticleFile -is [System.IO.FileInfo] -and $cachedArticleFile.Length -gt 0)
    })
}

    if ($ImportArticles -eq $true -and $articleBodyCandidates.Count -gt 0) {
        $null = Start-MigrationJob -Name "ArticleContents"
        Write-Host "Preparing local HTML for $($articleBodyCandidates.Count) article(s)." -ForegroundColor Cyan

        $articleAttachmentRoot = Join-Path $ITGlueExportPath 'attachments/documents'
        $Attachfiles = @(if (Test-Path -LiteralPath $articleAttachmentRoot) { Get-ChildItem -LiteralPath $articleAttachmentRoot -Recurse })
        $ImageMap = $ImageMap ?? @{}
        $documentImageRecoveryContext = New-ITGlueDocumentImageRecoveryContext -ApiBase $ITGAPIEndpoint -ApiKey $ITGKey -MigrationLogsPath $MigrationLogs
        # Now do the actual work of populating the content of articles
        $articleBodyProgressId = 32
        $articleBodyImageProgressId = 33
        $articleBodyTotal = $articleBodyCandidates.Count
        $articleBodyIndex = 0
        $ArticleErrors = try {
            foreach ($Article in $articleBodyCandidates) {
                try {
                $articleBodyIndex++
                if ($articleBodyTotal -gt 0) {
                    $articleBodyPercent = [math]::Min(99, [math]::Floor(($articleBodyIndex / $articleBodyTotal) * 100))
                    Write-Progress -Id $articleBodyProgressId -Activity "Preparing article bodies" -Status "Article $articleBodyIndex of $articleBodyTotal`: $($Article.Name)" -PercentComplete $articleBodyPercent
                }

                $page_out = ''
                $imagePath = $null
	    
                # Check for attachments
                $attachdir = $Attachfiles | Where-Object { $_.PSIsContainer -eq $true -and $_.Name -match $Article.ITGID }
                if ($Attachdir) {
                    $InFile = ''
                    $html = ''
                    $rawsource = ''
                }


                Write-Host "Starting $($Article.Name) in $($Article.Company.CompanyName)" -ForegroundColor Green
				
                $InFile = $Article.FullPath
				
                $rawsource = Get-Content -encoding UTF8 -LiteralPath $InFile -Raw -ErrorAction Stop
                $html = New-Object -ComObject "HTMLFile" -ErrorAction Stop
                if ($null -eq $Article.PSObject.Properties['SourceImages']) {
                    $Article | Add-Member -NotePropertyName SourceImages -NotePropertyValue @(Get-ITGlueArticleSourceImages -Content $rawsource)
                }
                if ($rawsource.Length -gt 0) {
                    $source = [regex]::replace($rawsource , '\xa0+', ' ')
                    $src = [System.Text.Encoding]::Unicode.GetBytes($source)
                    $html.write($src)
                    $images = @($html.Images)
                    $exportImageTags = @($images | ForEach-Object { [string]$_.outerHTML })
                    $articleBodyImageTotal = @($images).Count
                    $articleBodyImageIndex = 0

                    foreach ($imageObject in $images) {
                        $articleBodyImageIndex++
                        if ($articleBodyImageTotal -gt 0) {
                            $articleBodyImagePercent = [math]::Min(99, [math]::Floor(($articleBodyImageIndex / $articleBodyImageTotal) * 100))
                            Write-Progress -Id $articleBodyImageProgressId -ParentId $articleBodyProgressId -Activity "Processing article images" -Status "Image $articleBodyImageIndex of $articleBodyImageTotal for $($Article.Name)" -PercentComplete $articleBodyImagePercent
                        }

                    # Reset per-image so resolution and the error message never carry a stale path from a previous image/article
                    $fullImgUrl = $null; $fullImgPath = $null; $tnImgUrl = $null; $tnImgPath = $null
                    $matchedImage = $null; $foundFile = $null; $imagePath = $null
                    $imagePathResolvedFromAttachment = $false
                    $imageRecovery = $null
                    $sourceReferences = Get-ITGlueDocumentImageReferences @([string]$imageObject.src, [string]$imageObject.outerHTML)
                    if (($imageObject.src -notmatch '^http[s]?://') -or ($imageObject.src -match [regex]::Escape($ITGURL)) -or $sourceReferences.Ids.Count -gt 0 -or $sourceReferences.StepIds.Count -gt 0) {
                        $script:HasImages = $true
                        $imgHTML = $imageObject.outerHTML
                        Write-Host "Processing HTML: $imgHTML"
                        if ($imageObject.src -match [regex]::Escape($ITGURL)) {
                            $matchedImage = Update-StringWithCaptureGroups -inputString $imgHTML -type 'img' -pattern $ImgRegexPatternToMatch
                            if ($matchedImage) {
                                $tnImgUrl = $matchedImage.url
                                $tnImgPath = $matchedImage.path
                            } else {
                                $tnImgPath = $imageObject.src
                            }
                        }
                        else {
                            $basepath = Split-Path $InFile
                            
                            if ($fullImgUrl = $imgHTML.split('data-src-original="')[1]) {$fullImgUrl = $fullImgUrl.split('"')[0] }
                            $tnImgUrl = $imgHTML.split('src="')[1].split('"')[0]
                            if ($fullImgUrl) {$fullImgPath = Join-Path -Path $basepath -ChildPath $fullImgUrl.replace('/','\')}
                            $tnImgPath = Join-Path -Path $basepath -ChildPath $tnImgUrl.replace('/','\')
                        }
                        
                        Write-Host "Processing IMG: $tnImgPath"
                        
                        # Some logic to test for the original data source being specified vs the thumbnail. Grab the Thumbnail or final source.
                        if ($fullImgUrl -and ($foundFile = Get-Item -Path ([System.Management.Automation.WildcardPattern]::Escape($fullImgPath) + '*') -ErrorAction SilentlyContinue)) {
                            $imagePath = $foundFile.FullName
                        } elseif ($tnImgUrl -and ($foundFile = Get-Item -Path ([System.Management.Automation.WildcardPattern]::Escape($tnImgPath) + '*') -ErrorAction SilentlyContinue)) {
                            $imagePath = $foundFile.FullName
                        } elseif ($foundFile = Resolve-ITGlueArticleAttachmentImageFile -Article $Article -SourceValues @($fullImgUrl, $tnImgUrl, $imageObject.src, $imgHTML) -AttachmentFiles $Attachfiles -ExportPath $ITGlueExportPath) {
                            $imagePath = $foundFile.FullName
                            $imagePathResolvedFromAttachment = $true
                            Write-Host "Resolved inline attachment image from article attachments: $imagePath" -ForegroundColor Cyan
                        } elseif (($imageRecovery = Resolve-ITGlueDocumentImage -Article $Article -SourceValues @($fullImgUrl, $tnImgUrl, [string]$imageObject.src, $imgHTML) -ImageIndex ($articleBodyImageIndex - 1) -ExportImageTags $exportImageTags -Context $documentImageRecoveryContext).File) {
                            $imagePath = $imageRecovery.File.FullName
                            Write-Host "Recovered missing document image through the IT Glue API: $imagePath" -ForegroundColor Cyan
                        } else { 
                            Remove-Variable -Name imagePath -ErrorAction SilentlyContinue
                            Remove-Variable -Name foundFile -ErrorAction SilentlyContinue
                            Write-Warning "Unable to validate image file."
                            $ManualLog = [PSCustomObject]@{
                                    Document_Name = $Article.Name
                                    Company_Name  = $Article.Company.CompanyName
                                    HuduID        = $Article.HuduID
                                    Type          = "Article - Image"
                                    Field_Name    = "Image"
                                    Notes         = 'Missing image, file not found'
                                    Action        = "Neither $fullImgPath or $tnImgPath were found, validate the images exist in the export, or retrieve them from ITGlue directly"
                                    Data          = "$InFile"
                                    Hudu_URL      = $Article.HuduObject.url
                                    ITG_URL       = "$ITGURL/$($Article.ITGLocator)"
                                    ImageSources  = @($fullImgUrl, $tnImgUrl, [string]$imageObject.src, $imgHTML)
                                    ImageRecoveryReason = $imageRecovery.Reason
                            }
                            $null = $ManualActions.add($ManualLog)
                            continue
                    }
                    # Test the path to ensure that a file extension exists, if no file extension we get problems later on. We rename it if there's no ext.
                    if ($imagePath -and (Test-Path $imagePath -ErrorAction SilentlyContinue)) {
                        write-verbose "File present at purported image path: $imagePath... checking for image..."

                            try {
                                $imageType = Invoke-ImageTest $imagePath -ErrorAction Stop
                                if ($imageType) {
                                    write-verbose "$imagePath appears to contain image... normalizing..."
                                    # Stop on copy/conversion errors inside this helper too.
                                    $imageInfo = & {
                                        $ErrorActionPreference = 'Stop'
                                        Normalize-And-ConvertImage -InputPath $imagePath
                                    }
                                }
                            } catch {
                                $imagePreparationError = $_.Exception.Message
                                Write-Warning "Could not prepare image '$imagePath' in article '$($Article.Name)': $imagePreparationError. Continuing with the remaining images."
                                $ManualLog = [PSCustomObject]@{
                                    Document_Name = $Article.Name
                                    Type          = "Article - Image"
                                    Company_Name  = $Article.Company.CompanyName
                                    HuduID        = $Article.HuduID
                                    Field_Name    = "Image"
                                    Notes         = "Image validation or conversion failed"
                                    Action        = "Manually upload this image and update the article image URL"
                                    Data          = "Image: $imagePath; Error: $imagePreparationError"
                                    Hudu_URL      = $Article.HuduObject.url
                                    ITG_URL       = "$ITGURL/$($Article.ITGLocator)"
                                }
                                $null = $ManualActions.add($ManualLog)
                                continue
                            }
                            if ($imageType) {
                                write-verbose "$imagePath => $($imageInfo.FinalPath)"

                                $imagePath = $imageInfo.FinalPath ?? $imagePath
                                $OriginalFullImagePath = $imageInfo.Original

                                write-verbose "Uploading new/copied ITGlue image $OriginalFullImagePath => $imagePath"
                                try {
                                    if ($imagePathResolvedFromAttachment) {
                                        $NewImageURL = Convert-ITGlueArticleAttachmentImageToPublicPhoto -ImageFile (Get-Item -LiteralPath $imagePath) -Article $Article
                                        $ImageMap["$OriginalFullImagePath"] = $NewImageURL
                                    } else {
                                        $UploadImage = New-HuduPublicPhoto -FilePath $imagePath.ToLower() -record_id $Article.HuduID -record_type 'Article' -ErrorAction Stop
                                        $ImageMap["$OriginalFullImagePath"] = "$($UploadImage.public_photo.url)"
                                    }
                                    if ([string]::IsNullOrWhiteSpace([string]$ImageMap["$OriginalFullImagePath"])) { throw 'Hudu returned no image URL' }
                                } catch {
                    # issue during Upload
                                    if ($imageRecovery -and $imageRecovery.Record) {
                                        $imageRecovery.Record.Status = 'UploadFailed'
                                        $imageRecovery.Record.Problem = 'Recovered image could not be uploaded to Hudu'
                                        Save-ITGlueDocumentImageRecovery $Article $imageRecovery.Record $documentImageRecoveryContext
                                    }
                                    $ManualLog = [PSCustomObject]@{
                                        Document_Name = $Article.Name
                                        Type          = "Article - Image"
                                        Company_Name  = $Article.Company.CompanyName
                                        HuduID        = $Article.HuduID
                                        Field_Name    = "Image"
                                        Action        = "Failed to upload image to Hudu, manually upload and update the article with the new image URL"
                                        Notes         = 'Failed to upload image to Hudu'
                                        Data          = $_
                                        Hudu_URL      = $Article.HuduObject.url
				                        ITG_URL       = "$ITGURL/$($Article.ITGLocator)"
                                    }
                                    Write-ErrorObjectsToFile -ErrorObject $ManualLog -name "image-upload-err-$($imageInfo.basename)"
                                    $null = $ManualActions.add($ManualLog)
                                    continue
                                }
                                try {                                    
                                    if (-not $imagePathResolvedFromAttachment) {
                                        $NewImageURL = $UploadImage.public_photo.url.replace($HuduBaseDomain, '')
                                    }

                                    # Update the <img> tag src
                                    $imageObject.src = [string]$NewImageURL
                                    if ($imageRecovery -and $imageRecovery.Record) {
                                        $imageRecovery.Record.Status = 'Placed'
                                        $imageRecovery.Record.HuduImageUrl = [string]$NewImageURL
                                        Save-ITGlueDocumentImageRecovery $Article $imageRecovery.Record $documentImageRecoveryContext
                                    }
                                    Write-Host "Setting <img>.src to: $NewImageURL"

                                    # Try to find a matching <a> link around the image
                                    $ImgLink = ($html.Links | Where-Object { $imageObject.innerHTML -eq $imgHTML }) | Select-Object -First 1
                                    
                                    if ($ImgLink) {
                                        if ($ImgLink.PSObject.Properties.Match("href")) {
                                            $ImgLink.href = [string]$NewImageURL
                                        } else {
                                            Write-Host "Image link object found but 'href' property is not present on it"
                                        }
                                    } else {
                                        write-verbose "Image link object was not found for innerHTML: $imgHTML"
                                    }
                                } catch {
                    # issue during HTML replace / parse
                                    $ManualLog = [PSCustomObject]@{
                                        Document_Name = $Article.Name
                                        Type          = "Article - Image"
                                        Company_Name  = $Article.Company.CompanyName
                                        HuduID        = $Article.HuduID
                                        Field_Name    = "Image"
                                        Notes         = "Issue encountered during HTML image replacement."
                                        Action        = "Manually update the article with the new image URL"
                                        Data          = "New image URL: $NewImageURL; Error: $_"
                                        Hudu_URL      = $Article.HuduObject.url
				                        ITG_URL       = "$ITGURL/$($Article.ITGLocator)"
                                    }
                                    Write-ErrorObjectsToFile -ErrorObject $ManualLog -name "image-err-$($imageInfo.basename)"
                                    $null = $ManualActions.add($ManualLog)
                                }
                            } else {
                    # image not detected by imagemagick
                                $ManualLog = [PSCustomObject]@{
                                    Document_Name = $Article.Name
                                    Company_Name  = $Article.Company.CompanyName
                                    HuduID        = $Article.HuduID
                                    Type          = "Article - Image"
                                    Field_Name    = "Image"
                                    Notes         = 'Image Not Detected'
                                    Action        = "$imagePath not detected as image, validate the identified file is an image, or imagemagick modules are loaded"        
                                    Data          = "$InFile"
                                    Hudu_URL      = $Article.HuduObject.url
				                    ITG_URL       = "$ITGURL/$($Article.ITGLocator)"
                                }
                                Write-ErrorObjectsToFile -ErrorObject $ManualLog -name "image-nd-$($imagePath)"
                                $null = $ManualActions.add($ManualLog)

                            }
                        }
                    }
                }
                Write-Progress -Id $articleBodyImageProgressId -ParentId $articleBodyProgressId -Activity "Processing article images" -Completed
            
                $page_Source = $html.documentelement.outerhtml
                $page_out = [regex]::replace($page_Source , '\xa0+', ' ')
                        
            }
        
            if ($page_out -eq '') {
                $page_out = 'Empty Document in IT Glue Export - Please Check IT Glue'
            }
			
				
            $localContentPath = Set-HuduArticleLocalContent -Article $Article -Content $page_out -MigrationLogsPath $MigrationLogs -DebugFolderPath $debugFolder
            Write-Host "$($Article.name) local article HTML prepared at $localContentPath" -ForegroundColor Green
		
            $Article.Imported = "Content-Prepared-Locally"
                } catch {
                    Write-Warning "Failed to prepare local HTML for article '$($Article.Name)' from '$($Article.FullPath)': $($_.Exception.Message). Continuing with the remaining articles."
                    [PSCustomObject]@{
                        ErrorType       = 'Article Content Preparation Failed'
                        Details         = $_.Exception.Message
                        InFile          = $Article.FullPath
                        MigrationObject = $Article
                    }
                }
			
            }
        } finally {
            Write-Progress -Id $articleBodyImageProgressId -ParentId $articleBodyProgressId -Activity "Processing article images" -Completed
            Write-Progress -Id $articleBodyProgressId -Activity "Preparing article bodies" -Completed
        }

        $MatchedArticles | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\Articles.json"
        $ArticleErrors | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\ArticleErrors.json"
        $ManualActions | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\ManualActions.json"
        Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Articles Created Continue?" -DefaultResponse "continue to Passwords, please."

    }

############################### Passwords ###############################


#Check for Passwords Resume
if ($ResumeFound -eq $true -and (Test-Path "$MigrationLogs\Passwords.json")) {
    Write-Host "Loading Previous Paswords Migration"
    $MatchedPasswords = Get-Content "$MigrationLogs\Passwords.json" -raw | Out-String | ConvertFrom-Json
} else {
    $null = Start-MigrationJob -Name "Passwords"

    #Import Passwords
    Write-Host "Fetching Passwords from IT Glue" -ForegroundColor Green
    $PasswordSelect = { (Get-ITGluePasswordsWithRetry -page_size 1000 -page_number $i).data }

    $ITGPasswords = Import-ITGlueItems -ItemSelect $PasswordSelect -MigrationName 'Passwords'

    if ($ScopedMigration) {
        $OriginalPasswordsCount = $($ITGPasswords.count)
        Write-Host "Setting passwords to those in scope..." -foregroundcolor Yellow        
        $ITGPasswords         = $ITGPasswords | Where-Object { $ScopedCompanyIds -contains $_.attributes.'organization-id' }
        Write-Host "Passwords scoped... $OriginalPasswordsCount => $($ITGPasswords.count)"
    }

    try {
        Write-Host "Loading Passwords from CSV for faster import" -foregroundcolor Cyan
        $ITGPasswordsRaw = Import-CSV -Path "$ITGlueExportPath\passwords.csv"
    }
	catch {
        $ITGPasswordsSingle = foreach ($ITGRawPass in $ITGPasswords) {
            $ITGPassword = (Get-ITGluePasswordsWithRetry -id $ITGRawPass.id -include related_items).data
            $ITGPassword
        }
        $ITGPasswords = $ITGPasswordsSingle
    }
    
    Write-Host "$($ITGPasswords.count) IT Glue Passwords Found"

    $PasswordsInCSV = [System.Collections.ArrayList]::new()
    $PasswordsNotInCSV = [System.Collections.ArrayList]::new()

    $IdOrganizationMap = @{}
    foreach ($row in $ITGPasswordsRaw) {
        $IdOrganizationMap[[string]$row.id] = @{
            'password' = $row.password
            'otp_secret' = $row.otp_secret
        }
    }

    foreach ($row in $ITGPasswords) {
        if ($IdOrganizationMap.ContainsKey([string]$row.id) -eq $true) {
            $row.attributes | Add-Member -MemberType 'NoteProperty' -Name 'password' -Value $IdOrganizationMap[[string]$row.id].password
            $row.attributes | Add-Member -MemberType 'NoteProperty' -Name 'otp_secret' -Value $IdOrganizationMap[[string]$row.id].otp_secret
            [void]$PasswordsInCSV.Add($row)
        } else {
            [void]$PasswordsNotInCSV.Add($row)
        }
    }

    $MatchedPasswords = New-Object 'System.Collections.ArrayList'
    foreach ($itgpassword in $PasswordsInCSV) {
        [void]$MatchedPasswords.Add(
            [PSCustomObject]@{
                "Name"       = $itgpassword.attributes.name
                "ITGID"      = $itgpassword.id
                "HuduID"     = ""
                "Matched"    = $false
                "HuduObject" = ""
                "ITGObject"  = $itgpassword
                "Imported"   = ""
            }
        )
    }
    foreach ($itgpassword in $PasswordsNotInCSV) {
        $FullPassword = (Get-ITGluePasswordsWithRetry -id $itgpassword.id -include related_items).data
        [void]$MatchedPasswords.Add(
            [PSCustomObject]@{
                "Name"       = $itgpassword.attributes.name
                "ITGID"      = $itgpassword.id
                "HuduID"     = ""
                "Matched"    = $false
                "HuduObject" = ""
                "ITGObject"  = $FullPassword
                "Imported"   = ""
            }
        )
    }

    Write-Host "Passwords to Migrate"
    $MatchedPasswords | Sort-Object Name |  Select-Object Name | Format-Table


    $UnmappedPasswordCount = ($MatchedPasswords | Where-Object { $_.Matched -eq $false } | measure-object).count

    if ($ImportPasswords -eq $true -and $UnmappedPasswordCount -gt 0) {

        $importOption = Get-ImportMode -ImportName "Passwords"

        if (($importOption -eq "A") -or ($importOption -eq "S") ) {		

            foreach ($company in $CompaniesToMigrate) {
                Write-Host "Migrating $($company.CompanyName)" -ForegroundColor Green

                foreach ($unmatchedPassword in ($MatchedPasswords | Where-Object { $_.Matched -eq $false -and $company.ITGCompanyObject.id -eq $_."ITGObject".attributes."organization-id" })) {

                    Confirm-Import -ImportObjectName "$($unmatchedPassword.Name)" -ImportObject $unmatchedPassword -ImportSetting $ImportOption

                    Write-Host "Starting $($unmatchedPassword.Name)"

                    $PasswordableType = 'Asset'
                    $ParentItemID = $null
                    $RelatedWebsiteID = $null
		    
                    if ($($unmatchedPassword.ITGObject.attributes."resource-id")) {
						
                        if ($unmatchedPassword.ITGObject.attributes."resource-type" -eq "flexible-asset-traits") {
                            # Check if it has already migrated with Assets
                            $FoundItem = $MatchedAssetPasswords | Where-Object { $_.ITGID -eq $($unmatchedPassword.ITGID) }
                            if (!$FoundItem) {
                                Write-Host "Could not find password field on asset. ParentID: $($unmatchedPassword.ITGObject.attributes.`"resource-id`")"
                                $FoundItem = $MatchedAssets | Where-Object { $_.ITGID -eq $unmatchedPassword.ITGObject.attributes."resource-id" }
                                $ManualLog = [PSCustomObject]@{
                                    Document_Name = $FoundItem.name
                                    Field_Name    = $unmatchedPassword.ITGObject.attributes.name
                                    Type          = "Asset password field"
                                    Company_Name  = $unmatchedPassword.ITGObject."organization-name"
                                    HuduID        = $unmatchedPassword.HuduID
                                    Notes         = "Password from FA Field not found."
                                    Action        = "Manually create password"
                                    Data          = "Type: $($unmatchedPassword.ITGObject.attributes.`"resource-type`")"
                                    Hudu_URL      = $FoundItem.HuduObject.url ?? $unmatchedPassword.HuduObject.url ?? $company.HuduCompanyObject.url
                                    ITG_URL       = $unmatchedPassword.ITGObject.attributes."parent-url"
                                }
                                $null = $ManualActions.add($ManualLog)
                            } else {
                                Write-Host "Migrated with Asset: $($FoundItem.HuduID)"
                            }
                        } else {
                            # Check if it needs to link to websites
                            if ($($unmatchedPassword.ITGObject.attributes."resource-type") -eq "domains") {
                                $ParentItemID = ($MatchedWebsites | Where-Object { $_.ITGID -eq $($unmatchedPassword.ITGObject.attributes."resource-id") }).HuduID
                                if ($ParentItemID) {
                                    Write-Host "Matched to website/domain $ParentItemID; creating password at company scope because Hudu asset passwords cannot attach to websites." -ForegroundColor Yellow
                                    $RelatedWebsiteID = $ParentItemID
                                    $ParentItemID = $null
                                    $PasswordableType = $null
                                } else {
                                    Write-Host "Could not find website/domain to Match. ParentID: $($unmatchedPassword.ITGObject.attributes.`"resource-id`")"
                                    $ManualLog = [PSCustomObject]@{
                                        Document_Name = $unmatchedPassword.ITGObject.attributes.name
                                        Field_Name    = "N/A"
                                        Type          = $unmatchedPassword.HuduObject.asset_type ?? "Domain Password"
                                        Company_Name  = $company.CompanyName
                                        HuduID        = $unmatchedPassword.HuduID
                                        Notes         = "Password could not be related to domain."
                                        Action        = "Manually relate password"
                                        Data          = "Type: $($unmatchedPassword.ITGObject.attributes.`"resource-type`")"
                                        Hudu_URL      = $unmatchedPassword.HuduObject.url ?? $company.HuduCompanyObject.url
                                        ITG_URL       = $unmatchedPassword.ITGObject.attributes."parent-url"
                                    }
                                    $null = $ManualActions.add($ManualLog)
                                }

                            } else {
                                # Deal with all others
                                $ParentItemID = (Find-MigratedItem -ITGID $($unmatchedPassword.ITGObject.attributes."resource-id")).HuduID
                                if ($ParentItemID) {
                                    Write-Host "Matched to $ParentItemID" -ForegroundColor Green
                                } else {
                                    Write-Host "inter-company password relation will be resolved later."
                                }
                            }
                        }
                    }
					
                    if (!($($unmatchedPassword.ITGObject.attributes."resource-type") -eq "flexible-asset-traits")) {

                        $validated_otp = "$($unmatchedPassword.ITGObject.attributes.otp_secret)".Trim().ToUpper()
                        if ($validated_otp) {
                            $isValidBase32 = $validated_otp -match '^[A-Z2-7]+$'
                            $lengthOK = $validated_otp.Length -ge 16 -and $validated_otp.Length -le 10000

                            $validated_otp = if ($isValidBase32 -and $lengthOK) { $validated_otp } else { $null }

                            if (-not ($isValidBase32 -and $lengthOK)) {
                                Write-Warning "Invalid OTP secret for $($unmatchedPassword.ITGObject.attributes.name): $($unmatchedPassword.ITGObject.attributes.otp_secret)... valid base32? $isValidBase32 length ok? $lengthOK (min / max is 16 / 10000 chars)"
                            }                            
                        }


                        $PasswordSplat = @{
                            name              = "$($unmatchedPassword.ITGObject.attributes.name)"
                            company_id        = $company.HuduCompanyObject.ID
                            description       = $unmatchedPassword.ITGObject.attributes.notes
                            in_portal         = $false
                            password          = $unmatchedPassword.ITGObject.attributes.password
                            url               = if ($url = $unmatchedPassword.ITGObject.attributes.url) {$url} Else {$null}
                            username          = $unmatchedPassword.ITGObject.attributes.username
                            otpsecret         = $validated_otp

                        }
                        if (-not [string]::IsNullOrWhiteSpace([string]$PasswordableType) -and $ParentItemID) {
                            $PasswordSplat.passwordable_type = $PasswordableType
                            $PasswordSplat.passwordable_id = $ParentItemID
                        }
                        if ([string]::IsNullOrWhiteSpace($unmatchedPassword.ITGObject.attributes.password) -or $unmatchedPassword.ITGObject.attributes.password.Length -lt 1) {
                            if ($true -eq $($AllowEmptyPasswords ?? $true)) {
                                write-host "Password value is empty for $($unmatchedPassword.ITGObject.attributes.name), assuming it is vaulted. setting blank password with A256GCM encryption to preserve the record and metadata for replacing later." -ForegroundColor DarkCyan
                                $PasswordSplat.password = "A256GCM.WAS-BLANK-REPLACE-WITH-REAL-PASSWORD"
                            } else {
                                $manualActions.add([PSCustomObject]@{
                                    name              = "$($unmatchedPassword.ITGObject.attributes.name)"
                                    company_id        = $company.HuduCompanyObject.ID
                                    description       = $unmatchedPassword.ITGObject.attributes.notes
                                    passwordable_type = $PasswordableType
                                    passwordable_id   = $ParentItemID
                                    in_portal         = $false
                                    password          = ""
                                    Type              = "Password"
                                    Hudu_URL      	  = $unmatchedPassword.HuduObject.url
                                    ITG_URL           = if ($url = $unmatchedPassword.ITGObject.attributes.url) {$url} Else {$unmatchedPassword.ITGObject.attributes.'resource-url'}
                                    username          = $unmatchedPassword.ITGObject.attributes.username
                                    otpsecret         = "removed for security purposes"
                                    problem           = "password was null or empty"
                                })
                                $unmatchedPassword.matched = $false
                                Write-Warning "$($HuduNewPassword.Name) Has been skipped and added to manual actions due to being empty"
                                continue
                            }
                        }
                        $HuduNewPassword = (New-HuduPassword @PasswordSplat).asset_password 
                        if ($RelatedWebsiteID -and $HuduNewPassword.id) {
                            try {
                                $WebsitePasswordRelation = New-HuduRelation -FromableType 'Website' -FromableID $RelatedWebsiteID -ToableType 'AssetPassword' -ToableID $HuduNewPassword.id -Description 'Imported IT Glue domain password'
                                if ($WebsitePasswordRelation) {
                                    Write-Host "Related Website $RelatedWebsiteID to Password $($HuduNewPassword.id)" -ForegroundColor Green
                                }
                            } catch {
                                Write-Warning "Password $($HuduNewPassword.id) was created, but the website relation to $RelatedWebsiteID failed: $_"
                                $ManualLog = [PSCustomObject]@{
                                    Document_Name = $unmatchedPassword.ITGObject.attributes.name
                                    Field_Name    = "N/A"
                                    Type          = "Domain Password Relation"
                                    Company_Name  = $company.CompanyName
                                    HuduID        = $HuduNewPassword.id
                                    Notes         = "Password was created, but could not be related to its website/domain."
                                    Action        = "Manually relate password to website/domain"
                                    Data          = "WebsiteID: $RelatedWebsiteID"
                                    Hudu_URL      = $HuduNewPassword.url ?? $company.HuduCompanyObject.url
                                    ITG_URL       = $unmatchedPassword.ITGObject.attributes."parent-url"
                                }
                                $null = $ManualActions.add($ManualLog)
                            }
                        }
                        $unmatchedPassword.matched = $true
                        $unmatchedPassword.HuduID = $HuduNewPassword.id
                        $unmatchedPassword."HuduObject" = $HuduNewPassword
                        $unmatchedPassword.Imported = "Created-By-Script"
                        $ImportsMigrated = $ImportsMigrated + 1
                        Write-host "$($HuduNewPassword.Name) Has been created in Hudu"
                        
                    }
                }
            }
        }


    } else {
        if ($UnmappedPasswordCount -eq 0) {
            Write-Host "All Passwords matched, no migration required" -foregroundcolor green
        } else {
            Write-Host "Warning Import passwords is set to disabled so the above unmatched passwords will not have data migrated" -foregroundcolor red
            Write-TimedMessage -Timeout 3 -Message "Press any key to continue or CTRL+C to quit"  -DefaultResponse "continue wrap-up of passwords, please."
        }
    }

    # Save the results to resume from if needed
    $MatchedPasswords | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\Passwords.json"
    
    $PasswordLabelTypeCache = @{}
    $PasswordLabelRequests = @()
    foreach ($passwordType in $( $($MatchedPasswords | Where-Object { $null -ne $_.huduObject -and $null -ne $_.HuduObject.id }).itgobject.attributes.'password-category-name' | Select-Object -Unique)) {
        if ([string]::IsNullOrWhiteSpace([string]$passwordType)) { continue }

        foreach ($labelablePassword in $($MatchedPasswords | Where-Object { $_.Itgobject.attributes.'password-category-name' -ieq $passwordType -and $null -ne $_.HuduObject -and $null -ne $_.HuduObject.id })) {
            $PasswordLabelRequests += [pscustomobject]@{
                LabelName  = $passwordType
                RecordType = 'AssetPassword'
                RecordId   = $labelablePassword.HuduObject.id
                RecordName = $labelablePassword.Name
            }
        }
    }
    if ($null -ne $PasswordLabelRequests -and $PasswordLabelRequests.Count -gt 0) {
        $PasswordLabelResults = Add-HuduMigrationLabels -Labels @($PasswordLabelRequests) -LabelTypeCache $PasswordLabelTypeCache -ThrottleLimit $MigrationParallelismLimit -UseFastLabelCommit $UseFastLabelCommit -CustomHeaders $HuduFastCommitHeaders
        $PasswordLabelResults | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\PasswordLabels.json"
    } else {
        Write-Host "No password labels to add. skipping."; $passwordLabelResults = @();
    }
    $ManualActions | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\ManualActions.json"
    Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Passwords Finished. Continue?"  -DefaultResponse "continue to Document/Article Updates, please."
}
Start-PreloadedRelationDataJob -RelationType Passwords -ItgObjects @($MatchedPasswords) -ITGKey $ITGKey -ITGAPIEndpoint $ITGAPIEndpoint -MigrationLogs $MigrationLogs -ScriptRoot (Join-Path $PSScriptRoot 'Public') -Force:($ResumeFound -ne $true) | Out-Null


############################### Wrap-Up ###############################

# Keep phase ordering and job tracking here; job helpers perform the phase work.
write-host "wrapup 1/10... setting asset layouts as active, enabling advanced website monitoring features" -ForegroundColor DarkCyan
$null = Start-MigrationJob -Name "Wrap-Up - Layouts"
foreach ($layout in Get-HuduAssetLayouts) {write-host "setting $($(Set-HuduAssetLayout -id $layout.id -Active $true).asset_layout.name) as active" }
if ($true -eq $DisableWebsiteMonitoring) {write-host "leaving websites unmonitored per user-config"} else {$MatchedWebsites.HuduObject | Where-Object {$_.id -and $_.id -gt 0} | Foreach-Object {write-host "Enabling advanced monitoring features for $($(Set-HuduWebsite -id $_.id -EnableDMARC 'true' -EnableDKIM 'true' -EnableSPF 'true' -DisableDNS 'false' -DisableSSL 'false' -DisableWhois 'false' -Paused 'false').name)" -ForegroundColor DarkCyan}}

$null = Start-MigrationJob -Name "Wrap-Up - Asset Content Retry"
try {
    . "$PSScriptRoot\Public\Jobs\Invoke-AssetContentRetry.ps1"
} finally {
    $null = Complete-MigrationJob -Name "Wrap-Up - Asset Content Retry" -CompletedAt (Get-Date)
}

$null = Start-MigrationJob -Name "LinkReplacement"
. "$PSScriptRoot\Public\Jobs\Invoke-InitialLinkReplacements.ps1"
Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Company Notes URLs Replaced. Continue?"  -DefaultResponse "continue to Manual Actions, please."
$ManualActions | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\ManualActions.json"


write-host "wrapup 2/10... adding attachments and replacing any found attachment links (this can take a while)"
$null = Start-MigrationJob -Name "Wrap-Up - Attachments"
. (Join-Path $PSScriptRoot 'Add-HuduAttachmentsViaAPI.ps1')

Write-Host "Articles - replacing IT Glue links, hard-coded images, attachment links, and hosted image anchors in one pass"
$null = Start-MigrationJob -Name "Wrap-Up - Article Link Replacement"
if (-not (Get-Command -Name Set-HuduImageAnchorsReplaced -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'Public/Set-HuduImageAnchorsReplaced.ps1')
}
. "$PSScriptRoot\Public\Jobs\Invoke-LinkReplacement.ps1"

$null = Start-MigrationJob -Name "Wrap-Up - Article Content Commit"
try {
    . "$PSScriptRoot\Public\Jobs\Invoke-ArticleContentCommit.ps1"
} finally {
    $null = Complete-MigrationJob -Name "Wrap-Up - Article Content Commit" -CompletedAt (Get-Date)
}

Write-Host "Assets - replacing rich text image and attachment links now that upload maps are available"
$null = Start-MigrationJob -Name "Wrap-Up - Asset Link Replacement"
. "$PSScriptRoot\Public\Jobs\Invoke-AssetRichTextLinkReplacement.ps1" -AttachmentUrlMapForReplacement $AttachmentUrlMapForReplacement -AttachmentUrlLookupForReplacement $AttachmentUrlLookupForReplacement
$null = Complete-MigrationJob -Name "Wrap-Up - Asset Link Replacement" -CompletedAt (Get-Date)
Write-TimedMessage -Timeout 3 -Message "Snapshot Point: Articles, attachments, and asset link replacements completed. Continue?" -DefaultResponse "continue to Manual Actions, please."
$ManualActions | ConvertTo-Json -depth 100 | Out-File "$MigrationLogs\ManualActions.json"


write-host "wrapup 3/10... Creating IPAM/Networks and Addresses if user-configured to do so... $($ImportConfigInterfaces)"
if ($true -eq $ImportConfigInterfaces){
    write-host "Calculations for addresses can take a while. Please be patient. If it looks like it's stuck, it's just crunching numbers from your $($MatchedConfigurations.count) possible configurations"; $null = Start-MigrationJob -Name "Wrap-Up - IPAM/Networks/Addresses";
    $ipamCompanyIds = @($CompaniesToMigrate.HuduID | Where-Object { [int]$_ -gt 0 } | ForEach-Object { [int]$_ } | Select-Object -Unique)
    $ipamMigrationItems = @($MatchedConfigurations) + @($MatchedLocations) + @($MatchedContacts) + @($MatchedAssets)
    $ipamAssets = @(Get-OmniIPAMMigrationAsset -MigrationItems $ipamMigrationItems -AllowedCompanyId $ipamCompanyIds)
    $MatchedInterfaces = @(Invoke-OmniIPAMSyncByAssetLayout -IPAddressFieldLabels $IPaddressFieldLabels -HostnameFieldLabels $HostnameFieldLabels -DefaultGatewayFieldLabels $gatewayFieldLabels -AssetLayouts $MatchedLayouts.HuduObject -CachedAssets $ipamAssets -AllowedCompanyId $ipamCompanyIds)
}

write-host "wrapup 4/10... $(if ($true -eq $allowSettingFlagsAndTypes) {"Setting"} else {"Skipping"}) optional flags and flag types..."
if ($true -eq $allowSettingFlagsAndTypes){
    $null = Start-MigrationJob -Name "Wrap-Up - Flags and Flag Types";
    . .\public\jobs\Add-HuduFlagsFlagtypes.ps1
}

write-host "wrapup 5/10... Standalone article attachment placeholders were handled during local article commit"; $null = Start-MigrationJob -Name "Wrap-Up - Articles as Attachments";

write-host "wrapup 6/10... Placing password folders if user-configured to do so... $($importPasswordFolders)"
if ($true -eq $importPasswordFolders){
    $null = Start-MigrationJob -Name "Wrap-Up - Password Folders";
    . .\public\Jobs\Process-PasswordFolders.ps1
}
write-host "wrapup 7/10... Placing checklists / checklist templates if user-configured to do so... $($importChecklists)"
if ($true -eq $importChecklists){
    $null = Start-MigrationJob -Name "Wrap-Up - Checklists";
    . .\public\Jobs\Process-Checklists.ps1
}

write-host "wrapup 8/10... adding missing relations (this can take a long while). Some errors may appear but can be safely ignored."  -ForegroundColor DarkCyan; $null = Start-MigrationJob -Name "Wrap-Up - Relations";
# set retry to off/false in HuduAPI module, this will save time during adding potentially existent relations.
if (get-command -name Set-HapiErrorsDirectory -ErrorAction SilentlyContinue){try {Set-HapiErrorsDirectory -skipRetry $true} catch {}}
. .\Get-MissingRelations.ps1

write-host "wrapup 9/10... archiving items..."  -ForegroundColor DarkCyan; $null = Start-MigrationJob -Name "Wrap-Up - Archiving Items";
. "$PSScriptRoot\Public\Jobs\Invoke-WrapUpArchiving.ps1"

write-host "wrapup 10/10... $(if ($true -eq ($shouldRunVaultJob ?? $false)) {"Running"} else {"Skipping"}) vault job to update vaulted passwords with real values..."
if ($true -eq ($shouldRunVaultJob ?? $false)){
    $null = Start-MigrationJob -Name "Wrap-Up - Vaulted Passwords";
    . .\Un-Vault-Passwords.ps1
    $null = Complete-MigrationJob -Name "Wrap-Up - Vaulted Passwords" -CompletedAt $(Get-Date)
} else {
    $null = Complete-MigrationJob -Name "Wrap-Up - Archiving Items" -CompletedAt $(Get-Date)
}

. "$PSScriptRoot\Public\Jobs\Write-PublicITGlueArticlesReport.ps1"

############################### End ###############################

$VaultedPasswords = $VaultedPasswords ?? @(); $unvaultedMatches = $unvaultedMatches ?? @();
$MatchedUploadFields = $MatchedUploadFields ?? @{}; $UnresolvedUploadFields = $UnresolvedUploadFields ?? @{};
foreach ($auxilliaryObj in @(@{Name="UnvaultedPasswords"; Created = $unvaultedMatches ?? @()}, @{Name = "passwordfolders"; Created = $MatchedPasswordFolders ?? @() }, @{Name="UploadFields"; Created = $MatchedUploadFields ?? @() }, @{Name="UnresolvedUploadFields"; Created = $UnresolvedUploadFields ?? @() }, @{Name = "checklists"; Created = $MatchedChecklists ?? @() }, @{Name="Interfaces-IPAM"; Created = ($MatchedInterfaces ?? @())})) {
    write-host "Writing json dump for $($auxilliaryObj.Name) created during migration for reference in manual actions and for audit purposes"
    $auxilliaryObj.Created | ConvertTo-Json -depth 75 | Out-File $(join-path $settings.MigrationLogs "created-$($auxilliaryObj.Name).json")
}

$CompletedAt = Get-Date
$Duration = $CompletedAt - $ScriptStartTime
$JobDurationReport = @(Get-MigrationJobDurationReport -ReportEndTime $CompletedAt)
$JobDurationSummary = ($JobDurationReport | Select-Object Job, Status, Started, Finished, Duration | Format-Table -AutoSize | Out-String).TrimEnd()

$MatchedChecklistsForSummary = @($MatchedChecklists | Where-Object { $_ })
$GlobalProcessTemplatesMigrated = @($MatchedChecklistsForSummary | Where-Object { $_.HuduProcedure -and -not $_.HuduProcedure.company_id }).Count
$CompanyProcessTemplatesMigrated = @($MatchedChecklistsForSummary | Where-Object { $_.HuduProcedure -and $_.HuduProcedure.company_id }).Count
$ProcessRunsMigrated = @($MatchedChecklistsForSummary | Where-Object { $_.HuduProcedureRun -and $_.HuduProcedureRun.id }).Count

$MigratedArticleCount = @($MatchedArticles | Where-Object { [int]($_.HuduID) -gt 0 }).Count
# ImageMap counts distinct mapped source paths, not every image occurrence in article HTML.
$ArticleImageCount = if ($ImportArticles -eq $true) { $ImageMap.Count ?? 0 } else { 0 }
$ArticleImagesPerArticle = if ($ImportArticles -eq $true -and $MigratedArticleCount -gt 0) {
    [math]::Round($ArticleImageCount / $MigratedArticleCount, 2)
} else {
    'N/A'
}

$migratedItems = [ordered]@{
    'Companies Migrated'                         = Get-SafeCount $($MatchedCompanies | where-object {[int]($_.HuduID) -gt 0})
    'Locations Migrated'                         = Get-SafeCount $($MatchedLocations | where-object {[int]($_.HuduID) -gt 0})
    'Websites Migrated'                          = Get-SafeCount $($MatchedWebsites | where-object {[int]($_.HuduID) -gt 0})
    'Configurations Migrated'                    = Get-SafeCount $($MatchedConfigurations | where-object {[int]($_.HuduID) -gt 0})
    'IPAM Interfaces/Networks/Addresses Migrated'= $($MatchedInterfaces.ProcessedAssetCount | Measure-Object -Sum).sum ?? 0
    'Contacts Migrated'                          = Get-SafeCount $($MatchedContacts | where-object {[int]($_.HuduID) -gt 0})
    'Layouts Migrated'                           = Get-SafeCount $($MatchedLayouts | where-object {[int]($_.HuduID) -gt 0})
    'Assets Migrated'                            = Get-SafeCount $($MatchedAssets | where-object {[int]($_.HuduID) -gt 0})
    'Articles Migrated'                          = $MigratedArticleCount
    'Article Images Mapped'                      = $ArticleImageCount
    'Mapped Images Per Article'                 = $ArticleImagesPerArticle
    'Standalone Image Articles Converted To Photos' = Get-SafeCount $($MatchedArticles | Where-Object { $true -eq $_.StandaloneImageArticlePhotoCreated })
    'Passwords Migrated'                         = Get-SafeCount $MatchedPasswords
    'Password Folders Migrated'                  = Get-SafeCount $($MatchedPasswordFolders | where-object {[int]($_.HuduPasswordFolder.ID) -gt 0})
    'Passwords From Vault'                       = $VaultedPasswords.count ?? 0
    'Passwords Left Unvaulted'                   = ([int]($VaultedPasswords.count ?? 0) - [int]($unvaultedMatches.count ?? 0))
    'Relations Created'                          = Get-SafeCount $NewRelationsCreated
    'Upload Field Files Migrated'                = $MatchedUploadFields.count ?? 0
    'Upload Field Files Unresolved'              = $UnresolvedUploadFields.count ?? 0
    'Checklists / Checklist Templates Migrated'  = Get-SafeCount ($MatchedChecklists ?? @())
    'Hudu Global Process Templates Migrated'     = $GlobalProcessTemplatesMigrated
    'Hudu Company Process Templates Migrated'    = $CompanyProcessTemplatesMigrated
    'Hudu Process Runs Migrated'                 = $ProcessRunsMigrated
    'Manual Actions Count'                       = $($ManualActions.GetEnumerator() | Measure-Object).count
    'Manual Action Categories'                   = $($ManualActions.GetEnumerator().type | Select-Object -Unique | Measure-Object).count
"Locations Had $($(@($LocationLabelResults.HuduLabel.label_type_id) | Select-Object -Unique).Count) Label Types applied" = @($LocationLabelResults).Count
"Configurations Had $($(@($ConfigurationLabelResults.HuduLabel.label_type_id) | Select-Object -Unique).Count) Label Types applied" = @($ConfigurationLabelResults).Count
"Contacts Had $($(@($ContactLabelResults.HuduLabel.label_type_id) | Select-Object -Unique).Count) Label Types applied" = @($ContactLabelResults).Count
"Passwords Had $($(@($PasswordLabelResults.HuduLabel.label_type_id) | Select-Object -Unique).Count) Label Types applied" = @($PasswordLabelResults).Count
}

$archivedItems = [ordered]@{
    'Passwords Archived'       = $ptaresults.count ?? 0
    'Configurations Archived'  = $ctaresults.count ?? 0
    'Assets Archived'          = $ataresults.count ?? 0
    'Documents Archived'       = $documentArchiveResults.count ?? 0
    'Standalone Image Articles Archived' = $standaloneImageArticleArchiveResults.count ?? 0
}
$MigrationSummary = "$(Format-MigrationSummary -ScriptStartTime $ScriptStartTime -CompletedAt $CompletedAt -Duration $Duration -DebugFolder ($debugFolder ?? "$PSScriptRoot\debug") -MigrationLogs ($MigrationLogs ?? "$PSScriptRoot\debug\logs") -EstimatedCompletionAt $estimatedCompletionAt -EstimatedDuration $estimatedJobDuration -EstimateCommitWorkerCount $estimateParams.CommitWorkerCount -migratedItems $migratedItems -archivedItems $archivedItems)"
if ($JobDurationReport.Count -gt 0) {
    $MigrationSummary = @(
        $MigrationSummary
        '-------------------------------------------------------'
        'Job Durations'
        '-------------------------------------------------------'
        $JobDurationSummary
        '-------------------------------------------------------'
        'Paralellism Settings'
        '-------------------------------------------------------'
        $ParalellismSettingsInfo        
    ) -join [Environment]::NewLine

    $JobDurationReport | ConvertTo-Json -Depth 5 | Out-File "$MigrationLogs\JobDurations.json" -Encoding utf8
    $JobDurationSummary | Out-File "$MigrationLogs\JobDurations.txt" -Encoding utf8
}
$MigrationSummary | Out-File -FilePath "$MigrationLogs\MigrationSummary.txt" -Encoding utf8
Format-ManualActionsReport -ManualActions $ManualActions -OutputPath "$MigrationLogs\ManualActions.html" -summary $MigrationSummary
Write-Host $MigrationSummary -ForegroundColor DarkCyan

Write-TimedMessage -Message "Press any key to view manual actions" -Timeout 3  -DefaultResponse "continue, view generative Manual Actions webpage, please."
Start-Process "$MigrationLogs\ManualActions.html"
