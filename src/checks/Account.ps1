<#
    REAL check: Account and profile. Read-only. Facts: Get-AccountFacts (Account.Collect.ps1), read for the user
    signed in at the screen.
      usr-1-temp       signed in with a temporary profile = Critical (plain-language steps only: PC Scanner never
                       repairs the profile registry itself); a ".bak" profile key for this user or temporary-profile
                       events for this user in the last account.tempProfileEventDays = Warning; the same for other
                       accounts = Info
      usr-2-password   domain password expiry, in whole days. ONLY on a domain member, for a domain account, while
                       a domain controller answers (no card otherwise). Expired / <= passwordCriticalDays = Critical,
                       <= passwordWarningDays = Warning. Home PC: Info
      usr-3-profiles   profiles not used for account.oldProfileDays: their number and size (check only)
    PRIVACY: no SID, user name, profile path or date - counts, days and sizes only.
#>

$script:AccountLimits = @{
    PasswordWarnDays     = Get-Threshold 'account.passwordWarningDays'
    PasswordCriticalDays = Get-Threshold 'account.passwordCriticalDays'
    OldProfileDays       = Get-Threshold 'account.oldProfileDays'
    OldProfilesWarnGB    = Get-Threshold 'account.oldProfilesWarningGB'
    TempEventDays        = Get-Threshold 'account.tempProfileEventDays'
}

$script:AccountCommands = @{
    Temp     = "Get-CimInstance Win32_UserProfile | Where-Object { `$_.Loaded -and -not `$_.Special } | Select-Object Status; (Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' | Where-Object { `$_.PSChildName -like '*.bak' }).Count; Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Microsoft-Windows-User Profiles Service'; Id = 1511, 1515 } -MaxEvents 10 | Select-Object TimeCreated, Id"
    Password = "`$s = New-Object DirectoryServices.DirectorySearcher ([adsi]`"LDAP://<SID=`$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)>`"), '(objectClass=user)', @('msDS-UserPasswordExpiryTimeComputed'), 'Base'; [datetime]::FromFileTime(`$s.FindOne().Properties['msds-userpasswordexpirytimecomputed'][0])"
    Profiles = 'Get-CimInstance Win32_UserProfile | Where-Object { -not $_.Special } | Select-Object Loaded, LastUseTime'
}

function ConvertTo-AccountResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:AccountCommands
    $limits = $script:AccountLimits
    $homeProfile = $script:Profile -eq 'home'
    $who = Get-UserSourceArg -User $Facts.User
    $new = {
        param($Id, $Severity, $Key, $Command, $TextArgs = @{})
        New-ScanResult -Id $Id -CheckId 'account' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs
    }
    $failed = {
        param($Part, $Id, $Command, $Message = $Facts.Errors[$Part])
        New-CheckFailedResult -CheckId 'account' -Id "$Id-error" -PartKey "usr.part.$Part" -Message $Message -Command $Command
    }

    # 1. temporary profile
    if ($Facts.Errors['temp']) { & $failed 'temp' 'usr-1' $cmd.Temp }
    else {
        $t = $Facts.Temp
        if ($t.EventsError) { Write-Log -Level WARN -Message "User Profile Service events could not be read: $($t.EventsError)" }
        $tempArgs = @{
            who        = $who
            days       = [double]$limits.TempEventDays
            events     = [int]$t.Events
            eventsUser = [int]$t.EventsUser
            lastDays   = $(if ($null -ne $t.LastDaysAgo) { [int]$t.LastDaysAgo } else { '@nac.none' })
            bakOther   = [int]$t.BakOther
        }
        if ($t.IsTemp) { & $new 'usr-1-temp' 'Critical' 'usrTempNow' $cmd.Temp $tempArgs }
        elseif ($t.BakForUser) { & $new 'usr-1-temp' 'Warning' 'usrTempBackup' $cmd.Temp $tempArgs }
        elseif ([int]$t.EventsUser) { & $new 'usr-1-temp' 'Warning' 'usrTempRecent' $cmd.Temp $tempArgs }
        elseif ([int]$t.Events -or [int]$t.BakOther) { & $new 'usr-1-temp' 'Info' 'usrTempOther' $cmd.Temp $tempArgs }
        else { & $new 'usr-1-temp' 'OK' 'usrTempOK' $cmd.Temp $tempArgs }
    }

    # 2. domain password expiry: no card unless it applies (domain member, domain account, domain controller answers)
    $pw = $Facts.Password
    if ($Facts.Errors['password']) { & $failed 'password' 'usr-2' $cmd.Password }
    elseif ($pw -and $pw.Applies) {
        if ($pw.Error) { & $failed 'password' 'usr-2' $cmd.Password $pw.Error }
        else {
            $days = [int]$pw.DaysLeft
            $pwArgs = @{ days = [double][math]::Max(0, $days); warn = [double]$limits.PasswordWarnDays }
            $severity, $key = if ($pw.NeverExpires) { 'Info', 'usrPasswordNever' }
            elseif ($pw.MustChange -or $days -le 0) { 'Critical', 'usrPasswordExpired' }
            elseif ($days -le $limits.PasswordCriticalDays) { 'Critical', 'usrPasswordSoon' }
            elseif ($days -le $limits.PasswordWarnDays) { 'Warning', 'usrPasswordSoon' }
            else { 'OK', 'usrPasswordOK' }
            if ($homeProfile -and $severity -in 'Warning', 'Critical') { $severity = 'Info' }
            & $new 'usr-2-password' $severity $key $cmd.Password $pwArgs
        }
    }

    # 3. old profiles
    if ($Facts.Errors['profiles']) { & $failed 'profiles' 'usr-3' $cmd.Profiles }
    else {
        $pr = $Facts.Profiles
        $gb = [double][math]::Round([double]$pr.OldBytes / 1GB, 1)
        $profileArgs = @{
            count  = [int]$pr.Count
            old    = [int]$pr.Old
            days   = [double]$limits.OldProfileDays
            # nothing readable (other users' folders without Administrator rights): "unknown", never "0 GB"
            size   = $(if ($pr.PSObject.Properties['SizeUnknown'] -and $pr.SizeUnknown) { '@' + (Get-RightsTextKey 'usr.sizeUnknown') }
                else { [scriptblock]::Create("Get-Text -Key '$(if ($pr.SizeComplete) { 'usr.sizeValue' } else { 'usr.sizeAtLeast' })' -Arguments @{ n = $gb }") })
            limit  = [double]$limits.OldProfilesWarnGB
        }
        if (-not [int]$pr.Old) { & $new 'usr-3-profiles' 'OK' 'usrProfilesOK' $cmd.Profiles $profileArgs }
        else { & $new 'usr-3-profiles' $(if ($gb -ge $limits.OldProfilesWarnGB) { 'Warning' } else { 'Info' }) 'usrProfilesOld' $cmd.Profiles $profileArgs }      # size unknown: Info
    }
}
