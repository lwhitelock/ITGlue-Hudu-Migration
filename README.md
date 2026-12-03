
# [ITGlue Hudu Migration (*Hudu Technologies Official Fork*)](https://github.com/Hudu-Technologies-Inc/ITGlue-Hudu-Migration)

**Hudu-Technologies-Inc/ITGlue-Hudu-Migration**

> [!NOTE]
> This is the Hudu Technologies Fork of an amazing open-source project.
>
>The original project was started by Luke Whitelock and often being maintained by Mendy Green and community contributors. This fork is tested for and intended to be used with the very newest Hudu versions. It includes some features that may not (yet) be present in the main repo, [here](https://github.com/lwhitelock/ITGlue-Hudu-Migration). It also includes a more rigid minimum Hudu version requirement.

> [!CAUTION]
> **Please Read this entire document before you begin**

# Getting Started
You'll want to make sure your Hudu instance is prepared for migration and that the machine you use to run this migration (executable or PowerShell) is also properly prepared.

> [!IMPORTANT]
> **Increase your Hudu API rate limit before starting the migration** [use these instructions](#increase-hudu-rate-limit) to avoid significantly longer migration times. Self-hosted users should increase their rate limit using the instructions in the Prerequisites section below, while Hudu-hosted users should [contact Hudu Support Via Web](https://support.hudu.com/hc/en-us/requests/new) or [Email support@hudu.com](mailto:support@hudu.com) to request a temporary rate limit increase.

> [!CAUTION]
> Depending on the size of your ITGlue instance, the migration script can take thirty minutes or several hours to run (we've seen it take as long as 24 hours). As such, it's highly recommended to run the migration script on a Windows Server or a machine that has ***Windows Update and Sleep [temporarily] disabled***


> [!IMPORTANT]
> You must be on the ITGlue **Enterprise Plan** (or a legacy plan with API Access) to be able to run the migration.

## Windows executable (recommended)

**This is how most people run the migration.** The repository includes the Windows launcher **`ITGlue-Hudu-Migration-GUI.exe`**. It prepares an environment file from the form you fill out, then runs the main PowerShell script from your selected repository folder.

<img width="1248" height="1066" alt="H83uf1uxHZ2OZnqzbyMXl (1)" src="https://github.com/user-attachments/assets/09386a13-79ab-4da2-8f46-cd121da5b5f0" /> <img width="1244" height="1192" alt="u8AsTcss0nzSAjYT5tXzc (1)" src="https://github.com/user-attachments/assets/eeb70697-89cc-4666-99cb-d7f46133600c" />


- **How to run:** Clone or download the repository and run **`ITGlue-Hudu-Migration-GUI.exe`** (double-click or from a terminal). Select the repository folder containing the migration scripts. You still need ITGlue and Hudu API keys, a compatible Hudu instance, and either automated export access or an existing ITGlue export--work through **What you'll need** and **Prerequisites** later in this document before you start.
- **Settings:** Full initialization saves `settings\settings.json`, `logs`, and `errors` in a fresh debug folder. It honors an unused absolute debug-folder path from the launcher, or generates a unique timestamped folder when none is supplied.
- **Use PowerShell instead** if you rely on a customized **`environ.example`**, want full session control over variables, or need to manually invoke post-run scripts such as **`Get-MissingRelations.ps1`**, **`Move-AssetsToNewLayout.ps1`**, **`Add-HuduAttachmentsViaAPI.ps1`**, or **`Replace-HuduBase64Images.ps1`** -note, these are ran as part of the main script and are always ran, so you likely wont need to consider post-run scripts.

## What the script does migrate:
- Companies
- Contacts
- Locations
- Configurations
- Domains
- Flexible Asset Layouts
- Flexible Assets
- Documents with folder structure
- Passwords (with OTP codes)
- IP Addresses / Networks
- Document Links
- Password folders (flattened to single-level)
- ! Checklists / checklist templates (optional, JWT): imported as **Hudu procedures/processes**; add users to Hudu first so checklist assignees can be matched where possible

Items marked with **!** require **JWT** authentication (ITGlue session token from your browser) and are intended for advanced users. Extracting a JWT requires web access and your browser’s developer tools. If you are unsure, skip these options.

New contact layouts use native Email and Phone fields, both visible in the asset list.
Email selection prefers the ITGlue primary email, then the first nonempty email.
Phone selection prefers Direct, then Work, then other labels; within each preference,
primary wins, followed by source order. Existing ITGlue notes and additional labeled
emails/phones are preserved in the rich-text Notes field with `mailto:`/`tel:` links.
Phone extensions are included in Notes, including the selected phone's extension.
Existing layouts and already migrated contacts are not retroactively converted;
completed contact phases are still skipped when resuming a migration.

Number, percentage, and currency fields use decimal strings
and version-aware validation. See [numeric field mapping and validation](docs/NumberFields.md)
for currency overrides, manual-review behavior, and HuduAPI module recommendations.

## What the script does not migrate:
- Permissions (Folders, Companies, Passwords, KBs, etc.)
- share links- you'll have to enable those on the Hudu side and get the new links shared out.


## What you'll need
- An ITGlue API Key with password access (API access is generally limited to the Enterprise plan)
- Your IT Glue API URL
- A Hudu instance (either self-hosted or cloud hosted)
- A Hudu API Key
- Your Hudu URL
- A full export of your IT Glue tenant, prepared automatically by the migration or manually if you prefer. It's recommended to put a halt on IT Glue data updates once you initiate an export.

# My ITGlue URL?

Note- since CName-pointed itglue custom domains are now-discuraged, if you are using a custom domain for your ITglue instance, be sure to use that for your itglue url when asked or filling out environment variables in GUI or file.

Both `ITGAPIEndpoint` and `ITGURL` can be omitted, set to `$null`, or left blank. Initialization validates the API region through organizations, then derives the tenant URL from a contact's `attributes.resource-url`, keeping only the scheme and host. If contacts are unavailable or provide no usable resource URL, locations are checked next. Resolved settings are saved before starting exports. A supplied tenant URL is preserved. If neither contacts nor locations provide a usable resource URL, interactive runs ask for the tenant URL; unattended runs require `ITGURL` to be supplied.

If a supplied API region returns **401** or an unusable response, the script checks the other official regions (North America, Europe, and Australia) and saves an endpoint that accepts your key. If every region rejects the key, verify that the key is correct and active. A **403** in the first region checked stops with IP Access Control guidance. If no region can be validated, the error identifies the attempted endpoints and their responses. Authentication and region validation failures are reported separately from missing Password Access.

# Prerequisites -  ***Hudu Instance***

It's recommended to have a fresh Hudu install with no integrations setup. You'll want to sync things like companies and contacts from your PSA and configurations from your RMM **after** the migration is completed. Don’t setup any custom Asset Layouts and let the migration create the initial assets.

If you have existing asset layouts in Hudu, rename them (for example suffix `"-original"`) before you begin, or use a **layout prefix** in the migration prompts so new ITGlue layouts do not collide with existing Hudu layouts. For newer versions of Hudu, it is recommended that if you are signing in for the first time, to click 'skip setup'

<img width="1135" height="696" alt="image" src="https://github.com/user-attachments/assets/8a9b7e01-8de6-479a-b5de-6e23afdfa470" />

If you've already elected to run through setup, that is fine, but you will need to clear out any asset layouts created as a result. It is slightly easier to 'skip setup' in the first place, but either way is fine, as long as you are using a layout prefix for your migration or (ideally) you've cleaned out any existing layouts before running. (removal pictured below)

<img width="2784" height="1742" alt="image" src="https://github.com/user-attachments/assets/899a777f-c9a5-458a-a1c6-9a9c1fb21cf5" />

> [!IMPORTANT]
> Before Starting, **make sure that any core feature that you want to migrate objects for is enabled.**
> ***Talk to your administrator if you are not authorized to check this or ensure they are turned on.***

If a core feature is configured for migration but not turned on / enabled in Hudu, the process will notify you in the console window and exit early.

<img width="1161" height="1169" alt="image" src="https://github.com/user-attachments/assets/a5378e14-43fd-45d3-b094-7da96b4adffe" />


**1. Make sure you are on a known-compatible Hudu version**

This fork requires **Hudu `2.48.0` or newer**. Versions **`2.37.0`** and **`2.44.1`-`2.44.3`** are blocked. Upgrade self-hosted instances before running the migration.

<a name="increase-hudu-rate-limit"></a>

**2. Make sure Hudu's ratelimit has been increased**

If you're self hosted, It's best to set ratelimit to be high. To do so, you can add this to your .env file and perform a docker compose down/up. If you're Cloud/Hudu hosted, the script will automatically wait if it hits the rate limit and will continue automatically, although this can add quite a bit of time!

***~$*** ```echo "RATE_LIMIT_REQUESTS=9999999" >> ~/hudu2/.env```
Contact Hudu support [support@hudu.com](support@hudu.com) and we can increase your ratelimit for you.

**3 (optional).** If you're just starting out of Hudu and don't have any important data in Hudu, it's best to start with a fresh instance.

  **Self-hosted reset:**

***~$*** ```cd ~/hudu2/ && docker compose down --volumes && docker compose up -d```

  **Cloud-hosted reset:** 
Contact Hudu support [support@hudu.com](support@hudu.com) and we can reset your instance for you. 

***Resetting your instance is completely optional and not necessary to complete the migration***

# Prerequisites - ***ITGlue Instance***

It's highly encouraged to perform a clean up of your IT Glue environment, such as removing any duplicate records and deleting any old data you don’t want to migrate.

Check that your Flexible Layouts don’t have any fields named the same thing on the same layout. For example, if you have two fields called Pre-Shared Key on the "Wireless" asset (One for primary one for guest), rename one of them to prevent script errors. 

ITGlue allows for more than one client to exist with the same Name but Hudu does not. Same-names will be suffixed with a -number to keep things unique. 

Company matching ignores case and trims/collapses whitespace (including nonbreaking
spaces), while preserving punctuation and accents. Hudu names are indexed once so
each IT Glue company uses a direct lookup. Duplicate source names receive distinct suffixes and match those
suffixed names on later runs. Ambiguous destination matches stop for resolution.
If company creation fails or returns no valid ID, the migration refreshes Hudu
companies once to recover an existing match; an unresolved failure stops before
recording that company as migrated.

Blank passwords in ITGlue will cause issues on import and cause the entire password to fail. 

Make sure the API Key you're using has password access, and that all passwords have values, if they're important.


## Data Export

The current migration flow can prepare the IT Glue export for you. If the configured `ITGlueExportPath` does not exist or is empty, the script will request a full-tenant export through the IT Glue API, wait for the download URL, download the ZIP, and extract it with 7-Zip before continuing.

Manual export still works as a legacy fallback. See [Addendum - Manual Export Legacy](#addendum---manual-export-legacy).

## API Keys

### ITGlue API Key

1. Log into ITGlue as a Super Admin, navigate to the Admin center, and click the "API keys" tab at the top.
2. You want to create a new key (+) and be sure to check off "Password Access"
3. Store the API key in a safe place as ITGlue will only show you the key once. 

Initialization automatically removes copy/paste artifacts from ITGlue keys, including whitespace, line breaks, zero-width characters, and copied quotes. `Normalize-ITGlueAPIKey` preserves ASCII letters, digits, `.`, `_`, and `-`, and warns with only the number of characters removed. Keys loaded from saved settings are also cleaned and saved encrypted in the active run's settings. Cleanup cannot repair an incorrect or revoked key; verify the API endpoint matches your ITGlue region if authentication still fails.

<img width="750" alt="IT_Glue_Migration_Guide" src="https://github.com/user-attachments/assets/f1f4868a-760f-46e2-ac94-cabf08146991" />

### Hudu API Key

1. Log into your Hudu tenant as a Super Admin
2. Go to Admin>API Keys
3. Click "+ New API Key"
4. Select "Full access" Radio Button
5. Check View passwords, Delete data, and ***(future-use)*** Export Data
6. Click create
7. Store the API key in a safe place as Hudu will only show you the key once.

<img width="1114" height="1016" alt="image" src="https://github.com/user-attachments/assets/450e9107-3f78-4137-88b5-08ecd5da6ca9" />

## Prerequisites - ***Migration Script Setup***

1. **Ensure the machine you're running the migration from has PowerShell 7+**
You can [download newest powershell release here](https://github.com/powershell/powershell/releases)

> [!IMPORTANT]
> You must run the script using **PowerShell 7+** (`pwsh.exe`). It will _not_ run in **Windows PowerShell 5.x** (`powershell.exe`).
>
>*Currently, the script has only been tested on x86_64 Windows systems. Although Windows ARM, macOS, and Linux have PowerShell available to them, the script has not been tested on those Operating Systems and is not recommended as the script has a lot of dependencies*

2. Running the script

> [!IMPORTANT]
> Some important things to note about the migration:
> - The script will, for the most part, mirror Flexible Assets in ITGlue. The script ***will not merge asset layouts from ITGlue into ones in Hudu***. Because of this, the script prompts you to create a prefix for asset layouts coming from ITGlue. It's highly recommended to set up a prefix in the script (such as ITG-) as if there is an existing asset layout in Hudu, it will cause a collision and those asset layouts will be skipped.
> - The script will prompt you on what data types you would like to move (you don't have to migrate everything if you don't want to)
> - The script will prompt you to run the script unattended--it can take several hours for the script to run start-to-finish, so unattended mode allows you to set it to run autonomously. If you choose not to run unattended, it _does not_ time out, so you can "continue" the script at any time
> - By default, the lowest-level folders will be included in your articles migration. Previously, this was not the default behavior. To change this, you can set this variable to false `$IncludeIgnoredFirstArticleDirectory = $false` in your environment file
> - Your internal docs, by default will go into your Global KB. This is usually how to do things in Hudu. However, if you want to migrate internal documents into your internal company instead, set this variable to true `PlaceInternalDocsInInternalCompany = $true` in your environment file (inside the settings hashtable).

Settings are saved to `settings\settings.json` inside the current run's debug folder. Saved settings include encrypted API keys, URLs, prefixes, and export paths. No settings file is automatically discovered in `%APPDATA%` or through old folder/path variables. To deliberately use a saved configuration as input for a new Full run, pass `-SettingsFile 'C:\path\settings.json'` to the main script; that input file is left unchanged.

1. Download/Clone the _entire_ repo into a folder on your computer.
2. Use Dot Sourcing to run the main file ". .\ITGlue-Hudu-Migration.ps1" from the path of where you extracted the ZIP file of the repo.
3. You'll be prompted for the initial setup and it will save the settings to a file.
4. Keep the run's debug folder for its saved configuration, migration logs, and any later helper work.

GUI, environment-file, and direct main-script launches all use Full initialization. To name a run yourself, supply an absolute `$debugFolder` in your environment file (for example, `$debugFolder = 'C:\Migrations\debug-acme'`) or use the GUI's debug-folder field. The folder must be unused; empty `settings`, `logs`, and `errors` directories prepared by the GUI are accepted. All output paths are derived from that folder, so retained child-path variables cannot redirect settings or logs elsewhere. Leave `$debugFolder = $null` to generate a unique timestamped folder. A bare main-script relaunch ignores the previous run's retained debug path and creates a fresh folder.

Before writing settings or initializing API modules, Full atomically creates `.hudu-migration-run.json` using the filesystem's create-only-if-absent operation. Only one process can claim the same folder. The marker records a run ID, process ID, and UTC creation time, without credentials. Full stops if the folder is already claimed or contains existing data. The marker remains after completion or interrupted startup; choose a new folder for another Full run. Lite can reopen the existing run without replacing its claim. Full uses the supplied launcher settings or the known current run's configuration and asks for missing values, without automatically reading unrelated saved profiles or overwriting previous migration logs.

`Add-HuduAttachmentsViaAPI.ps1` and `Get-MissingRelations.ps1` use Lite initialization when needed. Dot-sourced in the same invocation scope, they reuse that run's settings and matches. Run state is caller-owned; no global registry or parent-scope lookup selects another invocation's run. From another scope or terminal, select the run explicitly, for example `. .\Get-MissingRelations.ps1 -SettingsFile 'C:\path\debug-run\settings\settings.json'`. Without an active run in that scope or an explicit file, Lite stops before creating folders or initializing API modules. Lite does not download exports, refresh the HuduAPI checkout, or ask the Full migration-preference questions. Separate migrations can continue to use the existing shared HuduAPI checkout.

Flexible asset upload fields support both single-file objects and arrays of files, including saved assets in resumed runs. Resolution first uses the ITGlue `/files/<id>` value to find exported files such as `photos-upload-photos/40478374-IMG_1070.JPG`, even if the export renamed the original. Filename fallbacks search the asset's attachment folder, layout-and-field folder, layout folders, then the rest of the attachment/upload exports, using normalized names and byte sizes to rank matches. Equally likely files remain unresolved for review. The main migration's `created-UploadFields.json` and `created-UnresolvedUploadFields.json` contain one entry per file, keyed by Hudu asset ID, field name, and one-based file index; unresolved entries include the reason and any ambiguous candidate paths. Upload failures and oversized files do not prevent later files in the same field from being processed.

`ArticleBase.json` now preserves a `SourceImages` array containing each original image tag, its IDs, filenames, and zero-based position before HTML parsing or URL rewriting.

Numeric fields use source metadata and conservative monetary-label inference without field overrides. Currency labels without an explicit currency use the ITGlue datacenter default: USD for North America, EUR for Europe, and AUD for Australia, each with two decimal places. Explicit supported currency codes take precedence. Other currencies keep plain numeric storage when their precision is unknown. Numeric values accept scientific notation and unambiguous grouping or decimal separators; currency and percentage markers must match the destination field. Currency amounts are rounded to the destination precision, with midpoints rounded away from zero (for example, 12.345 becomes 12.35), and each changed amount produces a warning. Ambiguous formatting (such as a lone comma in 1,234), conflicting currency markers, overflow, and values outside destination bounds are recorded for manual review.


It's best to run the script via dot-sourcing a copy of **environ.example** that has been filled out (if you use the environ file, rename it to something like migration.ps1 -- make sure it has the .ps1 extension so you can run it!) or via dot-sourcing the main script. It's best to store the script somewhere easy to run such as C:\temp

**For example, all of the packaged scripts in the repo will automatically run if dot-sourcing from environ file, otherwise, you'll have to manually run them at the end:**

***main invocation***


```. .\migration.ps1``` (the modified environ.example file -- recommended) 

or

```. .\ITGlue-Hudu-Migration.ps1```

### Article link replacement performance

Article link replacement builds the image lookup once and uses up to eight local
workers, limited by processor count and `MigrationParallelismLimit`. Workers share
compact URL/image lookup tables and read local HTML only when scheduled. At most
one article per worker is running or buffered, in addition to the existing prepared
commit list. Replacement phases and article results retain their original order;
standalone media/photo creation and commit preparation still run on the parent thread.

To tune this independently of API commit workers, set
`$ArticleLinkReplacementThrottleLimit = 8` in your PowerShell session or environment
script before starting the migration. Accepted values are 1–32; use `1` for serial
processing with the same prebuilt lookups, or `2` for lower additional memory usage.
This override is a PowerShell variable, not a launcher or saved JSON setting.

Offline equivalence and failure checks: `pwsh -NoProfile -File tests/ArticleLinkReplacement.Tests.ps1`.
Add `-Benchmark` to time a synthetic workload against the serial repeated-lookup path.

Article-body preparation records image validation/conversion failures in
`ManualActions.json` and continues with the remaining images and articles. An
article whose HTML cannot be prepared is recorded in `ArticleErrors.json` and is
excluded from content commits. A resumed run checks each article's local HTML;
missing or empty caches are rebuilt from the IT Glue export using the existing
article IDs. Keep the original export available when resuming. Prepared articles
retain their local content and do not repeat image uploads.

Offline preparation/recovery checks: `pwsh -NoProfile -File tests/ArticleContentPreparation.Tests.ps1`.


# Advanced / Other Use Cases

## 1. Scoped Migrations - 

For scoped migrations, you can either set $ScopedMigration=2 in your environment file or elect for a scoped migration in the initialization questions. It's the final question before things kick off. 

Just before companies are migrated, you'll be able to select which ITGlue companies you'd like to include in transferring to Hudu. Only the companies you choose and assets/configurations/websites/contacts/locations belonging to those companies will transfer.

## 2. Merging ITGlue Organization Types

If you have designated an organization type (like vendor, partner, non-profit, manufacturer, client, etc), you can elect to merge one of these ITGlue organization types to a single Hudu company. If you choose this option during startup questions (or if you include $ScopeOrgTypes = 1 in your env file), you'll first select which org type will be merged into a single company in Hudu. Then you'll enter the company ID for the target company. 

Any other org types will migrate as usual, but this one org type will be centralized to one hudu company.

## 3. Checklists and checklist templates (optional, JWT)

When you opt in during the migration, checklists and checklist templates are imported using a **JWT** from ITGlue (see the **!** items at the top of this document under **What the script does migrate**). Tag-style relations to checklists from other assets are still not migrated--plan for manual cleanup where needed.

ITGlue and Hudu use similar names for different concepts, so the migration follows this model:

| Source | Scope | Reusable | Due dates / assignees | Hudu target |
| --- | --- | --- | --- | --- |
| ITGlue checklist template | Admin | Yes | No | Hudu global process template, or company process template when the template is tied to a matched ITGlue organization |
| ITGlue checklist | Company | No | Sometimes | Hudu process run on Hudu 2.41.0+ only when run-only metadata exists and the checklist's company is matched; otherwise a company/global process template with imported tasks |
| Hudu global process template | Admin | Reusable across companies | No | Closest ITGlue equivalent: checklist template |
| Hudu company process template | Company | Reusable inside one company | No | Closest ITGlue equivalent: checklist template |
| Hudu process run | Company/global/asset | No | Yes | Closest ITGlue equivalent: checklist |

Hudu process mapping:

- ITGlue checklist templates are reusable definitions, so they become Hudu process templates. With a matched company they become company process templates; otherwise they become global process templates.
- ITGlue checklists become company/global process templates first. On Hudu 2.41.0+, they are kicked off as process runs only when run-only metadata like due dates, assignees, or start/completion dates is present.


Checklist template tasks are retrieved from ITGlue's checklist template task endpoint. Checklist tasks and checklist template tasks are not interchangeable, which is why a preloaded checklist cache should be regenerated if it was created before this distinction was added.

In Chrome, you'll need the "JWT Inspector:"

<img width="206" height="276" alt="image" src="https://github.com/user-attachments/assets/fcd43f21-0c6e-47fe-a0af-d3356ebbcc6b" />
<img width="1502" height="650" alt="image" src="https://github.com/user-attachments/assets/7432610f-2899-4aa8-8b2b-33abee9596b4" />
(You might have to refresh the page to get it to show). 

Then when you click “copy token to clipboard,” that’s what you’ll need to copy into the script. 

## 4. Layout Transfers with HuduAssetLayoutTransfer.exe

You'll be prompted for a source layout to get assets from and a target/destination layout.
For the standalone script, above, a template, named mapping.ps1 will be generated. You'll also see a 'sourcefields.json' file which is for reference.

Using the labels in the 'sourcefields.json', you'll fill out the from='label' fields in mapping.ps1

Just about any source field_type can be mapped to a richtext field or a text field. Just be sure to enable HTML-stripping when targeting a text field with richtext data.

You can also add multiple source field labels to the SMOOSHLABELS array, which will combine data from said fields into a richtext field or a text field.

For filling out locationdata fields, just be sure to fill those out as if they were their own fields, even though they are themselves a singular field. 
For more information on this specific tool, please see [Switching layouts guide](./SwitchingLayouts.md)

***Layout transfer tool was made with ps2exe, which does make some false positives in AV software until code-signing is worked-in, but it is completely safe.***

## 5. Organizations with Vaulted Passwords

If you have organizations that include vaulted or AES-256-GCM encrypted passwords that require a passphrase to access (not common), you'll need to perform the migration as usual, then run the `Un-Vault-Passwords.ps1` script afterwards in the same session.

If you have many orgs with vaulted passwords, they will each need to be exported on a org-by-org basis from itglue (and can be combined.)

once you have your unvaulted password CSV(s), you can run 

```powershell
. .\Un-Vault-Passwords.ps1
```

in the same powershell session. It will prompt you for the path to your unvaulted CSV file (one csv at a time) and will decrypt and update your passwords after verifying the matches with you.


# Please Read!

We use the Magick.NET libraries that you can find [here](https://github.com/dlemstra/Magick.NET/)  Please review the licensed rights for Magick.NET here [Here](https://github.com/dlemstra/Magick.NET/blob/main/License.txt)

> ###### -These are used only when the image extension was not properly retained in the export, and so we need to determine the type and rename them. We first grab file signatures, but when those are unreliable, we fall back to trusty ImageMagick-

7Zip CLI is also bundled with this project. Please review the licensed rights for 7zip [Here](./7zip/License.txt)


---


**The original blog post may still be relevant in some cases but is mostly outdated.** See [this link instead](https://mspbook.mspgeek.org/books/hudu-scripts-in-progress/page/itglue-to-hudu-migration) or [this other link here](https://demort.hosteddocs.io/shared_article/7BKhGktLGN1FEDSVEkh1bLpF)


# Known Issues
 - Relations to SSL Certificates are not currently included

# Disclaimer

This migration tool (PowerShell scripts, packaged executable, and all other items in the repository) is provided "as-is" without any warranties or guarantees, express or implied. The authors and Hudu Technologies make no guarantees regarding the accuracy, reliability, or suitability of the script for any purpose.

By using this tool, you acknowledge that you do so at your own risk. The authors and Hudu Technologies shall not be liable for any damages, losses, or issues that may arise from its use, including but not limited to data loss, system failures, or security breaches. Always review the code thoroughly and test it in a safe environment before deploying it in a production setting.


## Community & Socials

[![Hudu Community](https://img.shields.io/badge/Community-Forum-blue?logo=discourse)](https://community.hudu.com/)
[![Reddit](https://img.shields.io/badge/Reddit-r%2Fhudu-FF4500?logo=reddit)](https://www.reddit.com/r/hudu)
[![YouTube](https://img.shields.io/badge/YouTube-Hudu-red?logo=youtube)](https://www.youtube.com/@hudu1715)
[![X (Twitter)](https://img.shields.io/badge/X-@HuduHQ-black?logo=x)](https://x.com/HuduHQ)
[![LinkedIn](https://img.shields.io/badge/LinkedIn-Hudu_Technologies-0A66C2?logo=linkedin)](https://www.linkedin.com/company/hudu-technologies/)
[![Facebook](https://img.shields.io/badge/Facebook-HuduHQ-1877F2?logo=facebook)](https://www.facebook.com/HuduHQ/)
[![Instagram](https://img.shields.io/badge/Instagram-@huduhq-E4405F?logo=instagram)](https://www.instagram.com/huduhq/)
[![Feature Requests](https://img.shields.io/badge/Feedback-Feature_Requests-brightgreen?logo=github)](https://hudu.canny.io/)



# Release Notes

## Get-MissingRelations.ps1 updated to include from-document, from locations/contacts asssets, and including both related items specifications from ITglue
This script is run at the very end but is safe to run twice, with the Matched* variables existing from the migration, it'll loop through matched Configurations and Assets (Configurations and Flexible Assets in ITGlue) and pull the latest relations

It will save variable: `$RelationsToCreate` that can be used to build relations in Hudu using the `New-HuduRelation` command. Duplicate relations won't be created as it'll throw an error so it's safe to re-run.

# Addendum / historical

Legacy and historical notes live here so the main guide can stay focused on the current migration path.

- [Manual Export Legacy](#addendum---manual-export-legacy)
- [Replace Base64 Images](#addendum---replace-base64-images)

___
- `Replace-HuduBase64Images.ps1` has been updated to use the API and will be fully adapted for fixing completed imports that placed base64 images in articles.
___
## Version 1.2
Small bug fixes
## Version 1.1
Small bug fixes
## Version 2.0.0-beta (historical)

Older documentation referred to a **2.0.0-beta** line; the current **2.x** interactive migration on `main` is the supported path. The notes below still apply to companion utilities.

## Version 2.x - Well tested but still beta version (historical)
Older versions saved settings under `%APPDATA%\HuduMigration`. Current Full initialization always creates a fresh debug folder; those older profiles are read only when explicitly selected with `-SettingsFile`.

Settings that will be saved include API Keys, URLs, Prefixes, and so on. You can modify the settings.json file directly as long as you use values that are expected. 

**Settings that are not saved include the migration preferences (such as what entities to migrate)**

*TIP: Dot-source the main script from the repo root, for example `. .\ITGlue-Hudu-Migration.ps1`, so the session keeps answers in context and you can re-run as necessary.*

- Powershell Secure Strings are used in Settings to encrypt sensitive API Keys
- Full initialization now creates a fresh run; Lite helper initialization reuses an existing run.
- Keep each run's debug folder, including `settings`, `logs`, and `errors`.
- URL Rewrites have been updated to apply to all Rich Text asset fields, articles, Company Quick Notes, and Password notes
- Image Upload has been improved to use the Hudu API endpoint instead of Base64 and will include the best quality image available
- `Add-HuduAttachmentsViaAPI.ps1` uploads attachments through the Hudu API and checks existing uploads by destination type, asset ID, and exported filename. If existing uploads cannot be loaded, duplicate checks apply only within the current run.
- Previously unsupported tagged relations have been supplemented by doing regular related items instead of tags (Articles, AssetPasswords)
- Archived Assets will be archived even after migration
- URL rewriting uses your ITGlue tenant URL and standard ITGlue links; retired custom-domain settings are ignored.

### Addendum - Flags / FlagTypes (labels are preferred)
If you choose to migrate flags during setup, that path expects **Hudu `2.40.0` or later** (the script will prompt accordingly).

### Addendum - Replace Base64 Images
Use this script to replace previous migrations that embedded Base64 images into your articles. If your Hudu is crashing or running out of memory trying to retrieve articles, this will generally fix it. If API isn't sufficient for collecting the articles you can switch to direct database access with an older version of this script.


### Addendum - Manual Export Legacy

The manual export flow is the historical way to prepare migration data. It is still useful if API export is unavailable, disabled, or being handled separately.

1. Log into ITGlue as a Super Admin and go to Admin > Export. You can choose to run an export with or without activity logs. Activity logs are not needed for the migration and can make the export take longer. ITGlue will email you when the export is completed, normally within 30 minutes.
<img width="750"  alt="IT_Glue_Migration_Guide" src="https://github.com/user-attachments/assets/e5b2c49d-6ae5-4960-844e-5f28390de665" />

**Important:** If presented with a checkbox asking whether or not to include passwords, be sure to do so.

<img width="750" alt="include-passwords" src="https://github.com/user-attachments/assets/e75f9966-8eee-4696-b683-e8acbf150b17" />

2. Once the export is complete, navigate back to Admin > Export in ITGlue, download the ZIP file, and save it to a safe place. We generally recommend somewhere easy like `C:\temp\export`. ***Do not unzip the files yet.***

3. Extract the ZIP with 7-Zip into the folder configured as `ITGlueExportPath`. ITGlue exports can include filenames that Windows Explorer does not handle correctly, which can cause article files to extract with strange characters or fail to migrate cleanly.

Do not manipulate or rename the extracted files after extraction.
