<#
    REAL check: Windows support and licence. Read-only. Facts: Get-SupportFacts (Support.Collect.ps1).
    End-of-support dates: thresholds.json "supportDates" (Import-SupportDates in PCScanner.ps1), each with a source.
      sup-1-windows     Windows release still gets security updates? Ended: Windows 7 / 8 (or older) = Critical;
                        Windows 10 = Warning (a reason to PLAN the upgrade, not a broken PC; may be accepted as "my setting");
                        Windows 10 with an active ESU licence (Extended Security Updates) = Info;
                        a Windows 11 release = Warning (the next Windows 11 feature update is free and usually comes by
                        itself; the real danger, months without security updates, is the Updates card's Critical).
                        Ends within support.warnDaysBefore (90) days = Warning; OK. An Insider / preview build (enrolled in the
                        Insider programme, or a build NEWER than every build in supportDates) = Info, never "ended".
                        Windows Server = Info (not judged). A build PC Scanner does not know = Info
      sup-2-licence     Windows activated = OK; grace period / not activated / notification mode = Warning (a licence
                        matter: Windows without activation still gets security updates and keeps working)
      sup-3-tpm         TPM 2.0 ready = OK; missing, 1.2 or not ready = Warning (on Windows 10: Info - it is about the
                        future Windows 11 upgrade, not a fault now, and must not add up on top of the end of support)
      sup-4-secureboot  Secure Boot on = OK; off or legacy BIOS = Warning (on Windows 10: Info, same reason)
      sup-5-win11       Windows 10 only: the Windows 11 requirements PC Scanner can read (TPM 2.0, UEFI, RAM, disk,
                        64-bit). Info either way (the CPU is not checked): readiness for a future upgrade
      sup-6-office      Office 2010 / 2013 / 2016 / 2019 / 2021 / 2024 past or near its end of support = Warning (old
                        software, no active threat on its own; never Critical). No Office = no card
    The same in both PC profiles. PRIVACY: licence status and channel only, never the product key.
#>

$script:SupportLimits = @{
    WarnDays = Get-Threshold 'support.warnDaysBefore'
}

$script:SupportCommands = @{
    Windows  = "Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select-Object EditionID, DisplayVersion, CurrentBuild, UBR; Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\WindowsSelfHost\Applicability' -ErrorAction SilentlyContinue | Select-Object BranchName, EnablePreviewBuilds"
    Licence  = "Get-CimInstance SoftwareLicensingProduct -Filter ""ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL"" | Select-Object LicenseStatus, ProductKeyChannel, GracePeriodRemaining"
    Tpm      = 'Get-Tpm | Select-Object TpmPresent, TpmReady; (Get-CimInstance -Namespace root\cimv2\Security\MicrosoftTpm -ClassName Win32_Tpm).SpecVersion'
    Firmware = "`$env:firmware_type; Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -Name UEFISecureBootEnabled"
    Hardware = "Get-CimInstance Win32_ComputerSystem | Select-Object TotalPhysicalMemory; Get-CimInstance Win32_LogicalDisk -Filter ""DeviceID='`$env:SystemDrive'"" | Select-Object Size"
    Office   = "Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' | Select-Object VersionToReport, ProductReleaseIds"
}

# Windows 11 starts at build 22000: anything below is Windows 10 (or older). Windows 10 starts at 10240: below is 7 / 8.
$script:Windows11FirstBuild = 22000
$script:Windows10FirstBuild = 10240

# Which support date applies: Home / Pro (24 months per release), Enterprise / Education (36), LTSC.
function Get-WindowsEditionFamily {
    param([string]$Edition)
    if ($Edition -match '^(EnterpriseS|IoTEnterpriseS)') { return 'ltsc' }
    if ($Edition -match '^(Enterprise|Education|IoTEnterprise)') { return 'enterprise' }
    'homePro'
}

# @{ State = ok / ending / ended / insider / server / unknown; Release; End; Days; Family }. Pure.
function Get-WindowsSupportStatus {
    param([Parameter(Mandatory)]$Windows, [Parameter(Mandatory)][hashtable]$Dates, [Parameter(Mandatory)][datetime]$Now, [double]$WarnDays = 90)
    $family = Get-WindowsEditionFamily -Edition $Windows.Edition
    $status = @{ State = 'unknown'; Release = $null; End = $null; Days = $null; Family = $family }
    if ($Windows.Server) { $status.State = 'server'; return $status }
    $builds = @($Dates.Windows.Keys | ForEach-Object { [int]$_ })
    $newest = ($builds | Measure-Object -Maximum).Maximum
    # Insider first: a preview build has no end date of its own, so it is never "out of support"
    if ($Windows.Insider -or ($newest -and [int]$Windows.Build -gt $newest)) { $status.State = 'insider'; return $status }
    $entry = $Dates.Windows[[int]$Windows.Build]
    if (-not $entry) {
        # every Windows 10 feature update except the ones listed has ended; a Windows 11 build that is not listed is not guessed
        if ([int]$Windows.Build -lt $script:Windows11FirstBuild) { $status.State = 'ended' }
        return $status
    }
    $status.Release = $entry.Name
    $end = $entry[$family]
    if (-not $end -and $family -eq 'ltsc') { $end = $entry['enterprise'] }
    if (-not $end) { return $status }
    $status.End = $end
    $status.Days = [int][math]::Floor(($end.Date - $Now.Date).TotalDays)
    $status.State = if ($status.Days -lt 0) { 'ended' } elseif ($status.Days -le $WarnDays) { 'ending' } else { 'ok' }
    $status
}

# Office releases installed: 'm365' (subscription, always current), '2016', '2019', ... or 'unknown'. Pure.
function Get-OfficeReleases {
    param($Office)
    if (-not $Office -or -not $Office.Installed) { return @() }
    if (-not $Office.ClickToRun) {
        switch ([int](([string]$Office.Version).Split('.')[0])) { 14 { return @('2010') } 15 { return @('2013') } 16 { return @('2016') } default { return @('unknown') } }
    }
    # free add-ons that come with Office or Windows (OneNote, Skype for Business Basic, Access Runtime) are no Office
    # release: without a year in their id they would be taken for Office 2016
    $free = 'LanguagePack|Proofing|^OneNoteFree|^SkypeForBusinessEntry|^LyncEntry|^AccessRuntime'
    $releases = @(foreach ($product in @($Office.Products | Where-Object { $_ -and $_ -notmatch $free })) {
            if ($product -match '^(O365|M365|Microsoft365)') { 'm365' }
            elseif ($product -match '(20(1[0-9]|2[0-9]))') { $Matches[1] }
            elseif ($product -match '(Retail|Volume)$') { '2016' }        # Office 2016 Click-to-Run ids carry no year (HomeBusinessRetail)
            else { 'unknown' }
        })
    if (-not $releases.Count) { $releases = @('unknown') }
    @($releases | Select-Object -Unique)
}

function Format-SupportDate { param($Date) if ($Date) { $Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) } else { '-' } }

function ConvertTo-SupportResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:SupportCommands
    $new = { param($Id, $Severity, $Key, $Command, $TextArgs = @{}) New-ScanResult -Id $Id -CheckId 'support' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs }
    $failed = { param($Part, $Id, $Message = $Facts.Errors[$Part]) New-CheckFailedResult -CheckId 'support' -Id "$Id-error" -PartKey "sup.part.$Part" -Message $Message -Command $cmd[$Part] }
    $windows = $Facts.Windows
    # Windows 10: TPM / Secure Boot / Windows 11 readiness are about the future upgrade - Info, never piled on top
    $isWin10 = $windows -and -not $windows.Server -and [int]$windows.Build -ge $script:Windows10FirstBuild -and [int]$windows.Build -lt $script:Windows11FirstBuild
    $upgradeOnly = { param($Severity) if ($isWin10 -and $Severity -eq 'Warning') { 'Info' } else { $Severity } }

    # 1. Windows release
    if ($Facts.Errors['windows']) { & $failed 'windows' 'sup-1' }
    else {
        $status = Get-WindowsSupportStatus -Windows $windows -Dates $script:SupportDates -Now $Facts.Now -WarnDays ([double]$script:SupportLimits.WarnDays)
        $winArgs = @{
            name    = $windows.Caption
            version = $(if ($windows.DisplayVersion) { $windows.DisplayVersion } else { '-' })
            build   = '{0}.{1}' -f $windows.Build, $windows.Ubr
            release = $(if ($status.Release) { $status.Release } else { $windows.Caption })
            end     = Format-SupportDate $status.End
            days    = $(if ($null -ne $status.Days) { [double][math]::Abs($status.Days) } else { [double]0 })
            family  = "@sup.family.$($status.Family)"
            branch  = $(if ($windows.InsiderBranch) { $windows.InsiderBranch } else { '@sup.branchUnknown' })
            limit   = [double]$script:SupportLimits.WarnDays
        }
        switch ($status.State) {
            'insider' { & $new 'sup-1-windows' 'Info' 'supInsider' $cmd.Windows $winArgs }
            'server'  { & $new 'sup-1-windows' 'Info' 'supServer' $cmd.Windows $winArgs }
            'ended'   {
                if ([int]$windows.Build -lt $script:Windows10FirstBuild) { & $new 'sup-1-windows' 'Critical' 'supWindowsLegacy' $cmd.Windows $winArgs }
                elseif ([int]$windows.Build -ge $script:Windows11FirstBuild) { & $new 'sup-1-windows' 'Warning' 'supWindowsEnded' $cmd.Windows $winArgs }
                elseif ($Facts.PSObject.Properties['Esu'] -and $Facts.Esu -and $Facts.Esu.Active -eq $true -and -not $Facts.Errors['esu']) {
                    & $new 'sup-1-windows' 'Info' 'supWin10Esu' $cmd.Windows $winArgs
                }
                # Windows 10 without (seen) ESU: a real security risk, so a Warning - plan the upgrade, or accept it
                else { & $new 'sup-1-windows' 'Warning' $(if ($status.End) { 'supWin10Ended' } else { 'supWindowsEndedOld' }) $cmd.Windows $winArgs }
            }
            'ending'  { & $new 'sup-1-windows' 'Warning' 'supWindowsEnding' $cmd.Windows $winArgs }
            'ok'      { & $new 'sup-1-windows' 'OK' 'supWindowsOK' $cmd.Windows $winArgs }
            default   { & $new 'sup-1-windows' 'Info' 'supWindowsUnknown' $cmd.Windows $winArgs }
        }
    }

    # 2. activation
    if ($Facts.Errors['licence']) { & $failed 'licence' 'sup-2' }
    else {
        $licence = $Facts.Licence
        $licArgs = @{ channel = $(if ($licence.Channel) { $licence.Channel } else { '-' }); days = [double][math]::Floor([double]$licence.GraceMinutes / 1440) }
        if (-not $licence.Found -or $licence.Status -eq 0) { & $new 'sup-2-licence' 'Warning' 'supLicenceNone' $cmd.Licence $licArgs }
        elseif ($licence.Status -eq 1) { & $new 'sup-2-licence' 'OK' 'supLicenceOK' $cmd.Licence $licArgs }
        elseif ($licence.Status -eq 5) { & $new 'sup-2-licence' 'Warning' 'supLicenceNotification' $cmd.Licence $licArgs }
        else { & $new 'sup-2-licence' 'Warning' 'supLicenceGrace' $cmd.Licence $licArgs }
    }

    # 3. TPM
    $tpm = $Facts.Tpm
    if ($Facts.Errors['tpm']) { & $failed 'tpm' 'sup-3' }
    elseif (-not $tpm.Present) { & $new 'sup-3-tpm' (& $upgradeOnly 'Warning') 'supTpmNone' $cmd.Tpm }
    else {
        $tpmArgs = @{ version = $(if ($tpm.Version) { $tpm.Version } else { '-' }) }
        if (-not $tpm.Version) { & $new 'sup-3-tpm' 'Info' (Get-RightsTextKey 'supTpmVersionUnknown') $cmd.Tpm $tpmArgs }
        elseif ($tpm.Version -notlike '2.*') { & $new 'sup-3-tpm' (& $upgradeOnly 'Warning') 'supTpmOld' $cmd.Tpm $tpmArgs }
        elseif ($tpm.Ready -eq $false) { & $new 'sup-3-tpm' (& $upgradeOnly 'Warning') 'supTpmNotReady' $cmd.Tpm $tpmArgs }
        else { & $new 'sup-3-tpm' 'OK' 'supTpmOK' $cmd.Tpm $tpmArgs }
    }

    # 4. Secure Boot
    $firmware = $Facts.Firmware
    if ($Facts.Errors['firmware']) { & $failed 'firmware' 'sup-4' }
    elseif (-not $firmware.Uefi) { & $new 'sup-4-secureboot' (& $upgradeOnly 'Warning') 'supLegacyBios' $cmd.Firmware }
    elseif ($firmware.SecureBoot -eq $true) { & $new 'sup-4-secureboot' 'OK' 'supSecureBootOn' $cmd.Firmware }
    elseif ($firmware.SecureBoot -eq $false) { & $new 'sup-4-secureboot' (& $upgradeOnly 'Warning') 'supSecureBootOff' $cmd.Firmware }
    else { & $new 'sup-4-secureboot' 'Info' 'supSecureBootUnknown' $cmd.Firmware }

    # 5. Windows 11 readiness (Windows 10 only)
    if ($windows -and -not $windows.Server -and [int]$windows.Build -lt $script:Windows11FirstBuild) {
        $hw = $Facts.Hardware
        $missing = @()
        if ($Facts.Errors['tpm']) { $missing += Get-RightsTextKey 'sup.req.tpmUnknown' } elseif (-not $tpm.Present -or [string]$tpm.Version -notlike '2.*') { $missing += 'sup.req.tpm' }
        if ($firmware -and -not $firmware.Uefi) { $missing += 'sup.req.uefi' }
        if ($hw -and [double]$hw.RamGB -lt 3.5) { $missing += 'sup.req.ram' }           # "4 GB" PCs report a little less
        if ($hw -and $null -ne $hw.DiskGB -and [double]$hw.DiskGB -lt 60) { $missing += 'sup.req.disk' }  # "64 GB" disks show ~60 GB
        if ($hw -and -not $hw.Is64) { $missing += 'sup.req.x64' }
        $readyArgs = @{ list = New-JoinedTextArg -Keys $missing; ram = [double]$hw.RamGB; disk = [double]$hw.DiskGB }
        if ($missing.Count) { & $new 'sup-5-win11' 'Info' 'supWin11NotReady' $cmd.Hardware $readyArgs }
        else { & $new 'sup-5-win11' 'Info' 'supWin11Ready' $cmd.Hardware $readyArgs }
    }

    # 6. Office release
    if ($Facts.Errors['office']) { & $failed 'office' 'sup-6' }
    else {
        $releases = @(Get-OfficeReleases -Office $Facts.Office)
        if ($releases.Count) {
            $rank = @{ ended = 0; ending = 1; unknown = 2; ok = 3 }
            $worst = 'ok'; $names = @(); $ends = @()
            foreach ($release in $releases) {
                if ($release -eq 'm365') { $names += 'Microsoft 365 Apps'; continue }
                $entry = $script:SupportDates.Office[$release]
                $state = if (-not $entry -or -not $entry.End) { 'unknown' }
                else {
                    $days = [math]::Floor(($entry.End.Date - $Facts.Now.Date).TotalDays)
                    if ($days -lt 0) { 'ended' } elseif ($days -le [double]$script:SupportLimits.WarnDays) { 'ending' } else { 'ok' }
                }
                $names += $(if ($entry) { $entry.Name } else { 'Office' })
                if ($entry -and $entry.End) { $ends += Format-SupportDate $entry.End }
                if ($rank[$state] -lt $rank[$worst]) { $worst = $state }
            }
            $officeArgs = @{ name = ($names | Select-Object -Unique) -join ', '; end = $(if ($ends.Count) { ($ends | Select-Object -Unique) -join ', ' } else { '-' }); version = [string]$Facts.Office.Version }
            switch ($worst) {
                'ended'   { & $new 'sup-6-office' 'Warning' 'supOfficeEnded' $cmd.Office $officeArgs }
                'ending'  { & $new 'sup-6-office' 'Warning' 'supOfficeEnding' $cmd.Office $officeArgs }
                'unknown' { & $new 'sup-6-office' 'Info' 'supOfficeUnknown' $cmd.Office $officeArgs }
                default   { & $new 'sup-6-office' 'OK' $(if ($releases.Count -eq 1 -and $releases[0] -eq 'm365') { 'supOfficeM365' } else { 'supOfficeOK' }) $cmd.Office $officeArgs }
            }
        }
    }
}
