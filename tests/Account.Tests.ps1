. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Account.Collect.ps1')

# ---------- fake facts (same shape as Get-AccountFacts) ----------
function New-TempFacts { param([bool]$IsTemp = $false, [bool]$Bak = $false, [int]$BakOther = 0, [int]$Events = 0, [int]$EventsUser = 0, [object]$LastDays = $null)
    [pscustomobject]@{ IsTemp = $IsTemp; BakForUser = $Bak; BakOther = $BakOther; Events = $Events; EventsUser = $EventsUser; LastDaysAgo = $LastDays; EventsError = $null } }
function New-PasswordFacts { param([bool]$Applies = $true, [object]$Days = 30, [bool]$Never = $false, [bool]$MustChange = $false, [string]$Error)
    [pscustomobject]@{ Applies = $Applies; DaysLeft = $Days; NeverExpires = $Never; MustChange = $MustChange; Error = $(if ($Error) { $Error } else { $null }) } }
function New-ProfileFacts { param([int]$Count = 2, [int]$Old = 0, [double]$GB = 0, [bool]$Complete = $true)
    [pscustomobject]@{ Count = $Count; Old = $Old; OldBytes = [long]($GB * 1GB); SizeComplete = $Complete } }

function New-UserFacts {
    param($Temp = (New-TempFacts), $Password = (New-PasswordFacts -Applies $false), $Profiles = (New-ProfileFacts), [string]$Source = 'explorer')
    [pscustomobject]@{ User = [pscustomobject]@{ Source = $Source; OtherUser = $Source -ne 'process' }; Temp = $Temp; Password = $Password; Profiles = $Profiles; Errors = @{} }
}

function Get-Usr { param($Facts, $Id) Get-Card (ConvertTo-AccountResults -Facts $Facts) $Id }
function Get-AllText { param($Card) @('title', 'summary', 'details', 'why', 'steps' | ForEach-Object { Get-ResultText $Card $_ }) -join ' ' }

Describe 'Account: temporary profile' {
    It 'signed in with a temporary profile = Critical, with plain-language steps' {
        $card = Get-Usr (New-UserFacts -Temp (New-TempFacts -IsTemp $true)) 'usr-1-temp'
        $card.Severity | Should Be 'Critical'
        $card.TextKey | Should Be 'usrTempNow'
        $steps = @(Get-ResultText $card 'steps')
        $steps.Count | Should Be 4
        $steps[1] | Should Match 'Restart the PC'
        $steps[2] | Should Match 'Do not try this yourself'
    }
    It 'PC Scanner never repairs the profile registry: no fix is offered for any temporary-profile card' {
        foreach ($key in 'usrTempNow', 'usrTempBackup', 'usrTempRecent', 'usrTempOther') {
            @($script:FixRegistry.Values | Where-Object { $_.OfferedFor -contains $key }).Count | Should Be 0
        }
        $AllowedActions -join ',' | Should Not Match 'Profile'
    }
    It 'a ".bak" profile entry for this user = Warning' {
        (Get-Usr (New-UserFacts -Temp (New-TempFacts -Bak $true)) 'usr-1-temp').TextKey | Should Be 'usrTempBackup'
    }
    It 'temporary sign-ins of this user in the period = Warning, with the count and days' {
        $card = Get-Usr (New-UserFacts -Temp (New-TempFacts -Events 3 -EventsUser 2 -LastDays 4)) 'usr-1-temp'
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'summary' | Should Be '2 time(s) in the last 30 days'
        Get-ResultText $card 'details' | Should Match '4 days ago'
    }
    It 'only other accounts affected = Info; nothing = OK' {
        (Get-Usr (New-UserFacts -Temp (New-TempFacts -BakOther 1)) 'usr-1-temp').Severity | Should Be 'Info'
        (Get-Usr (New-UserFacts -Temp (New-TempFacts -Events 1)) 'usr-1-temp').Severity | Should Be 'Info'
        (Get-Usr (New-UserFacts) 'usr-1-temp').Severity | Should Be 'OK'
    }
    It 'says for whom it was read (the person at the screen, or PC Scanner''s own account)' {
        Get-ResultText (Get-Usr (New-UserFacts) 'usr-1-temp') 'details' | Should Match 'the user signed in at the screen'
        Get-ResultText (Get-Usr (New-UserFacts -Source 'process') 'usr-1-temp') 'details' | Should Match 'the account PC Scanner runs as'
    }
}

Describe 'Account: domain password expiry (days only)' {
    It 'no card unless the PC is in a domain and a domain controller answers' {
        Get-Usr (New-UserFacts) 'usr-2-password' | Should Be $null
    }
    It 'more than 14 days = OK; 14 or fewer = Warning; 3 or fewer = Critical; 0 = expired' {
        (Get-Usr (New-UserFacts -Password (New-PasswordFacts -Days 15)) 'usr-2-password').Severity | Should Be 'OK'
        $soon = Get-Usr (New-UserFacts -Password (New-PasswordFacts -Days 14)) 'usr-2-password'
        $soon.Severity | Should Be 'Warning'
        Get-ResultText $soon 'title' | Should Be 'Domain password expires in 14 days'
        (Get-Usr (New-UserFacts -Password (New-PasswordFacts -Days 3)) 'usr-2-password').Severity | Should Be 'Critical'
        (Get-Usr (New-UserFacts -Password (New-PasswordFacts -Days 0)) 'usr-2-password').TextKey | Should Be 'usrPasswordExpired'
        (Get-Usr (New-UserFacts -Password (New-PasswordFacts -Days -5)) 'usr-2-password').TextKey | Should Be 'usrPasswordExpired'
    }
    It '"must change at next sign-in" = expired; "never expires" = Info' {
        (Get-Usr (New-UserFacts -Password (New-PasswordFacts -Days 0 -MustChange $true)) 'usr-2-password').Severity | Should Be 'Critical'
        (Get-Usr (New-UserFacts -Password (New-PasswordFacts -Days $null -Never $true)) 'usr-2-password').TextKey | Should Be 'usrPasswordNever'
    }
    It 'Home PC: Info instead of Warning / Critical' {
        $script:Profile = 'home'
        try { (Get-Usr (New-UserFacts -Password (New-PasswordFacts -Days 2)) 'usr-2-password').Severity | Should Be 'Info' }
        finally { $script:Profile = 'work' }
    }
    It 'shows days only: no date, no account name' {
        $card = Get-Usr (New-UserFacts -Password (New-PasswordFacts -Days 10)) 'usr-2-password'
        @($card.TextArgs.Keys | Sort-Object) -join ',' | Should Be 'days,warn'
        Get-AllText $card | Should Not Match '\d{4}-\d{2}-\d{2}|\d{1,2}[./]\d{1,2}[./]\d{2,4}'
    }
    It 'cannot be read (e.g. PC Scanner runs as a local administrator) = grey card, without a SID' {
        $card = Get-Usr (New-UserFacts -Password (New-PasswordFacts -Error (Hide-UserSid 'Bind to LDAP://<SID=S-1-5-21-1-2-3-1104> failed'))) 'usr-2-error'
        $card.Severity | Should Be 'Unknown'
        Get-ResultText $card 'summary' | Should Not Match 'S-1-5-21'
    }
}

Describe 'Account: old profiles (number and size only)' {
    It 'none old = OK' { (Get-Usr (New-UserFacts) 'usr-3-profiles').TextKey | Should Be 'usrProfilesOK' }
    It 'old profiles below 20 GB = Info, from 20 GB = Warning' {
        $small = Get-Usr (New-UserFacts -Profiles (New-ProfileFacts -Count 5 -Old 2 -GB 6.24)) 'usr-3-profiles'
        $small.Severity | Should Be 'Info'
        Get-ResultText $small 'summary' | Should Be '2 unused for 90+ days, 6.2 GB'
        (Get-Usr (New-UserFacts -Profiles (New-ProfileFacts -Count 5 -Old 2 -GB 20)) 'usr-3-profiles').Severity | Should Be 'Warning'
    }
    It 'size not finished in time = "at least"' {
        Get-ResultText (Get-Usr (New-UserFacts -Profiles (New-ProfileFacts -Old 1 -GB 3 -Complete $false)) 'usr-3-profiles') 'summary' | Should Be '1 unused for 90+ days, at least 3 GB'
    }
    It 'measuring stops at its time limit and never follows links' {
        $root = Join-Path $script:TestTemp 'profile-size'
        if (Test-Path $root) { Remove-Item $root -Recurse -Force }
        New-Item -ItemType Directory -Path (Join-Path $root 'a') -Force | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $root 'a\f.bin'), (New-Object byte[] 2048))
        $full = Measure-ProfileBytes -Roots @($root) -BudgetMs 5000
        '{0}/{1}' -f $full.Bytes, $full.Complete | Should Be '2048/True'
        (Measure-ProfileBytes -Roots @($root) -BudgetMs -1).Complete | Should Be $false
    }
}

Describe 'Account: privacy and errors' {
    It 'an error from a part becomes a grey card for that part only' {
        $facts = New-UserFacts
        $facts.Errors['temp'] = 'Access denied'
        $cards = @(ConvertTo-AccountResults -Facts $facts)
        (Get-Card $cards 'usr-1-error').Severity | Should Be 'Unknown'
        (Get-Card $cards 'usr-3-profiles').Severity | Should Be 'OK'
    }
    It 'Get-AccountFacts returns no SID, and hides it in error messages' {
        Mock Get-SignedInUser { [pscustomobject]@{ Sid = 'S-1-5-21-9-8-7-1001'; Source = 'explorer'; IsProcessUser = $false; Hive = 'Registry::HKEY_USERS\S-1-5-21-9-8-7-1001' } }
        Mock Get-TempProfileFacts { throw 'Cannot find path HKEY_USERS\S-1-5-21-9-8-7-1001' }
        Mock Get-PasswordExpiryFacts { New-PasswordFacts -Applies $false }
        Mock Get-OldProfileFacts { New-ProfileFacts }
        $facts = Get-AccountFacts
        ($facts | ConvertTo-Json -Depth 5) | Should Not Match 'S-1-5-21'
        $facts.User.OtherUser | Should Be $true
        $facts.Errors['temp'] | Should Be 'Cannot find path HKEY_USERS\<user>'
    }
    It 'card texts in both languages never show a SID or a profile path' {
        $facts = New-UserFacts -Temp (New-TempFacts -IsTemp $true -Events 1 -EventsUser 1 -LastDays 0) -Password (New-PasswordFacts -Days 5) -Profiles (New-ProfileFacts -Old 1 -GB 2)
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try { foreach ($card in @(ConvertTo-AccountResults -Facts $facts)) { Get-AllText $card | Should Not Match 'S-1-5-21|C:\\Users\\\w' } }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'the category is registered, profile-aware, with its texts' {
        $check = @($script:CheckRegistry | Where-Object { $_.Id -eq 'account' })[0]
        $check.ProfileAware | Should Be $true
        $check.Background.Command | Should Be 'Get-AccountFacts'
        Get-Text -Key 'category.account' | Should Be 'Account and profile'
        Get-Text -Key 'category.access' | Should Be 'Network and access'
    }
}
