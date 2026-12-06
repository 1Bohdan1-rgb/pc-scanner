<#
    REAL check: Office apps - Outlook and Teams. Read-only. Facts: Get-OfficeFacts (Office.Collect.ps1).
    An app that is not installed is Info, never an error.
      off-1-office       Microsoft 365 / Office: version, update channel (Click-to-Run). Not installed = Info.
                         Work PC: a preview / beta channel = Warning (not meant for production PCs); Home PC = OK
      off-2-outlook      Outlook (classic): number of mail profiles. Not installed / no profile = Info
      off-3-datafiles    OST / PST sizes (never names): a file > office.dataFileWarningGB (40) = Warning
      off-4-addins       Outlook running in safe mode, add-ins Outlook disabled (Resiliency\DisabledItems) = Info
      off-5-teams        new Teams (MSTeams) / classic; cache folders > office.teamsCacheWarningGB (2) = Warning
      off-6-credentials  number of Office / Microsoft sign-ins in Credential Manager = Info (count only); not counted
                         when PC Scanner runs as another account than the user at the screen (cmdkey sees its own only)
    Per-user data is read for the user signed in at the screen (Get-SignedInUser in the collector).
    PRIVACY: no e-mail address, profile / account name, data file name or credential value is ever shown.
#>

$script:OfficeLimits = @{
    DataFileGB   = Get-Threshold 'office.dataFileWarningGB'
    TeamsCacheGB = Get-Threshold 'office.teamsCacheWarningGB'
}

$script:OfficeCommands = @{
    Office      = "Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' | Select-Object VersionToReport, Platform, ProductReleaseIds, UpdateChannel, CDNBaseUrl"
    Profiles    = "(Get-ChildItem 'HKCU:\Software\Microsoft\Office\16.0\Outlook\Profiles').Count"
    DataFiles   = 'Get-ChildItem "$env:LOCALAPPDATA\Microsoft\Outlook\*", "$env:USERPROFILE\Documents\Outlook Files\*" -Include *.ost, *.pst -File | Select-Object Extension, @{ n = ''GB''; e = { [math]::Round($_.Length / 1GB, 1) } }'
    Addins      = "Get-Item 'HKCU:\Software\Microsoft\Office\16.0\Outlook\Resiliency\DisabledItems'; Get-CimInstance Win32_Process -Filter ""Name='OUTLOOK.EXE'"" | Select-Object CommandLine"
    Teams       = 'Get-AppxPackage MSTeams | Select-Object Name, Version; Get-ChildItem "$env:LOCALAPPDATA\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams" -Recurse -File | Measure-Object Length -Sum'
    Credentials = "(cmdkey /list | Select-String 'target=').Count"
}

# Click-to-Run update channels (the GUID in UpdateChannel / CDNBaseUrl) and the policy names for them.
$script:OfficeChannels = @{
    '492350f6-3a01-4f97-b9c0-c7c6ddf67d60' = 'current'
    '64256afe-f5d9-4f86-8936-8840a6a4f5be' = 'currentPreview'
    '55336b82-a18d-4dd6-b5f6-9e5095c314a6' = 'monthlyEnterprise'
    '7ffbc6bf-bc32-4f92-8982-f9dd17fd3114' = 'semiAnnual'
    'b8f9b850-328d-4355-9145-c59439a0c4cf' = 'semiAnnualPreview'
    '5440fd1f-7ecb-4221-8110-145efaa6372f' = 'beta'
    'f2e724c1-748f-4b47-8fb8-8e0d210e9208' = 'ltsc2019'
    '5030841d-c919-4594-8d2d-84ae4f96e58e' = 'ltsc2021'
    '7983bac0-e531-40cf-be00-fd24fe66619c' = 'ltsc2024'
}
$script:OfficePolicyBranches = @{
    Current = 'current'; FirstReleaseCurrent = 'currentPreview'; MonthlyEnterprise = 'monthlyEnterprise'
    Deferred = 'semiAnnual'; FirstReleaseDeferred = 'semiAnnualPreview'; InsiderFast = 'beta'
}
# Channels with preview / test builds (Microsoft: for a few test users, not for production PCs).
$script:OfficePreviewChannels = @('currentPreview', 'semiAnnualPreview', 'beta')

$script:OfficeProducts = @{
    O365ProPlusRetail   = 'Microsoft 365 Apps for enterprise'
    O365BusinessRetail  = 'Microsoft 365 Apps for business'
    O365HomePremRetail  = 'Microsoft 365 Family / Personal'
    O365SmallBusPremRetail = 'Microsoft 365 Business'
}

# 'current', 'beta', ... or 'unknown'. A company policy decides before the installed setting.
function Get-OfficeChannel {
    param($Office)
    if ($Office.PolicyBranch -and $script:OfficePolicyBranches.ContainsKey([string]$Office.PolicyBranch)) { return $script:OfficePolicyBranches[[string]$Office.PolicyBranch] }
    if ($Office.ChannelId -and $script:OfficeChannels.ContainsKey([string]$Office.ChannelId)) { return $script:OfficeChannels[[string]$Office.ChannelId] }
    return 'unknown'
}

function Format-OfficeProducts {
    param([string[]]$Products)
    $names = @($Products | Where-Object { $_ } | ForEach-Object { if ($script:OfficeProducts.ContainsKey($_)) { $script:OfficeProducts[$_] } else { $_ } })
    if ($names.Count) { $names -join ', ' } else { 'Microsoft Office' }
}

# "80 MB" / "3.1 GB" in the current language.
function Format-OfficeSize {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return Get-Text -Key 'off.sizeGB' -Arguments @{ gb = [double][math]::Round($Bytes / 1GB, 1) } }
    Get-Text -Key 'off.sizeMB' -Arguments @{ mb = [double][math]::Round($Bytes / 1MB) }
}

# "OST 45.2 GB, PST 80 MB" (largest first) from 'ost:48535128064', ... - types and sizes only.
function Format-OfficeDataFiles {
    param([string[]]$Files)
    (@($Files | ForEach-Object { $kind, $bytes = $_ -split ':', 2; '{0} {1}' -f $kind.ToUpper(), (Format-OfficeSize -Bytes ([double]$bytes)) }) -join ', ')
}

function ConvertTo-OfficeResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:OfficeCommands
    $new = { param($Id, $Severity, $Key, $Command, $TextArgs = @{}) New-ScanResult -Id $Id -CheckId 'office' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs }

    # 1. Microsoft 365 / Office
    $office = $Facts.Office
    if ($Facts.Errors['office']) {
        New-CheckFailedResult -CheckId 'office' -Id 'off-1-error' -PartKey 'off.part.office' -Message $Facts.Errors['office'] -Command $cmd.Office
    }
    elseif (-not $office -or -not $office.Installed) { & $new 'off-1-office' 'Info' 'offOfficeNone' $cmd.Office }
    else {
        $channel = if ($office.ClickToRun) { Get-OfficeChannel -Office $office } else { 'msi' }
        $officeArgs = @{
            product  = Format-OfficeProducts -Products @($office.Products)
            version  = [string]$office.Version
            channel  = "@off.channel.$channel"
            platform = $(if ($office.Platform) { [string]$office.Platform } else { '-' })
            updates  = $(if ($office.UpdatesEnabled) { '@off.updatesOn' } else { '@off.updatesOff' })
        }
        if ($channel -in $script:OfficePreviewChannels -and $script:Profile -ne 'home') { & $new 'off-1-office' 'Warning' 'offOfficePreview' $cmd.Office $officeArgs }
        else { & $new 'off-1-office' 'OK' 'offOfficeOK' $cmd.Office $officeArgs }
    }

    # 2-4. Outlook (classic) - the data file and add-in cards only when it is installed
    $outlook = $Facts.Outlook
    if (-not $outlook -or -not $outlook.Installed) {
        & $new 'off-2-outlook' 'Info' 'offOutlookNone' $cmd.Profiles @{ newOutlook = $(if ($outlook -and $outlook.NewOutlook) { '@off.newOutlookYes' } else { '@off.newOutlookNo' }) }
    }
    else {
        if ($Facts.Errors['profiles']) {
            New-CheckFailedResult -CheckId 'office' -Id 'off-2-error' -PartKey 'off.part.profiles' -Message $Facts.Errors['profiles'] -Command $cmd.Profiles
        }
        elseif ([int]$outlook.ProfileCount -eq 0) { & $new 'off-2-outlook' 'Info' 'offOutlookNoProfile' $cmd.Profiles }
        else { & $new 'off-2-outlook' 'OK' 'offOutlookOK' $cmd.Profiles @{ count = [int]$outlook.ProfileCount } }

        if ($Facts.Errors['datafiles']) {
            New-CheckFailedResult -CheckId 'office' -Id 'off-3-error' -PartKey 'off.part.datafiles' -Message $Facts.Errors['datafiles'] -Command $cmd.DataFiles
        }
        else {
            $files = @($outlook.DataFiles | Sort-Object { [long]$_.Bytes } -Descending)
            if (-not $files.Count) { & $new 'off-3-datafiles' 'Info' 'offDataNone' $cmd.DataFiles }
            else {
                $limitBytes = [double]$script:OfficeLimits.DataFileGB * 1GB
                $large = @($files | Where-Object { [double]$_.Bytes -gt $limitBytes })
                $encoded = @($files | ForEach-Object { '{0}:{1}' -f $_.Kind, [long]$_.Bytes })
                $dataArgs = @{
                    count   = $files.Count
                    largest = [scriptblock]::Create("Format-OfficeSize -Bytes $([long]$files[0].Bytes)")
                    total   = [scriptblock]::Create("Format-OfficeSize -Bytes $([long]($files | Measure-Object -Property Bytes -Sum).Sum)")
                    limit   = [double]$script:OfficeLimits.DataFileGB
                    large   = $large.Count
                    list    = [scriptblock]::Create("Format-OfficeDataFiles -Files '{0}'" -f ($encoded -join "','"))    # sizes follow the language
                }
                if ($large.Count) { & $new 'off-3-datafiles' 'Warning' 'offDataLarge' $cmd.DataFiles $dataArgs }
                else { & $new 'off-3-datafiles' 'OK' 'offDataOK' $cmd.DataFiles $dataArgs }
            }
        }

        if ($Facts.Errors['addins']) {
            New-CheckFailedResult -CheckId 'office' -Id 'off-4-error' -PartKey 'off.part.addins' -Message $Facts.Errors['addins'] -Command $cmd.Addins
        }
        else {
            $disabled = @($outlook.DisabledAddins | Where-Object { $_ })
            $addinArgs = @{ count = $disabled.Count; list = $(if ($disabled.Count) { $disabled -join ', ' } else { '@off.none' }) }
            if ($outlook.SafeMode) { & $new 'off-4-addins' 'Info' 'offSafeMode' $cmd.Addins $addinArgs }
            elseif ($disabled.Count) { & $new 'off-4-addins' 'Info' 'offAddinsDisabled' $cmd.Addins $addinArgs }
            else { & $new 'off-4-addins' 'OK' 'offAddinsOK' $cmd.Addins $addinArgs }
        }
    }

    # 5. Teams
    $teams = $Facts.Teams
    if ($Facts.Errors['teams']) {
        New-CheckFailedResult -CheckId 'office' -Id 'off-5-error' -PartKey 'off.part.teams' -Message $Facts.Errors['teams'] -Command $cmd.Teams
    }
    else {
        $cacheBytes = [double]$teams.NewCacheBytes + [double]$teams.ClassicCacheBytes
        $kind = if ($teams.New -and $teams.Classic) { 'both' } elseif ($teams.New) { 'new' } elseif ($teams.Classic) { 'classic' } else { 'none' }
        $teamsArgs = @{
            kind    = "@off.teams.$kind"
            version = $(if ($teams.NewVersion) { [string]$teams.NewVersion } else { '-' })
            size    = [scriptblock]::Create("Format-OfficeSize -Bytes $cacheBytes")
            limit   = [double]$script:OfficeLimits.TeamsCacheGB
            # what is installed, with the version only when there is one ("Teams not installed", not "... (version -)")
            installed = $(if ($teams.NewVersion -and $kind -in 'new', 'both') { [scriptblock]::Create("Get-Text -Key 'off.teams.withVersion' -Arguments @{ name = (Get-Text -Key 'off.teams.$kind'); version = '$(([string]$teams.NewVersion) -replace "'", '')' }") } else { "@off.teams.$kind" })
        }
        if ($cacheBytes -gt [double]$script:OfficeLimits.TeamsCacheGB * 1GB) { & $new 'off-5-teams' 'Warning' 'offTeamsCacheLarge' $cmd.Teams $teamsArgs }
        elseif ($kind -eq 'none') { & $new 'off-5-teams' 'Info' 'offTeamsNone' $cmd.Teams $teamsArgs }
        elseif ($kind -eq 'classic') { & $new 'off-5-teams' 'Info' 'offTeamsClassic' $cmd.Teams $teamsArgs }
        else { & $new 'off-5-teams' 'OK' 'offTeamsOK' $cmd.Teams $teamsArgs }
    }

    # 6. Credential Manager - a count, never a value
    if ($Facts.Errors['credentials']) {
        New-CheckFailedResult -CheckId 'office' -Id 'off-6-error' -PartKey 'off.part.credentials' -Message $Facts.Errors['credentials'] -Command $cmd.Credentials
    }
    elseif ($Facts.User -and $Facts.User.OtherUser) { & $new 'off-6-credentials' 'Info' 'offCredentialsOther' $cmd.Credentials }   # cmdkey sees only its own account
    else { & $new 'off-6-credentials' 'Info' 'offCredentials' $cmd.Credentials @{ count = [int]$Facts.CredentialCount } }
}
