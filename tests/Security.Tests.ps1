. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Security.Collect.ps1')

# ---------- fake facts (same shape as Get-SecurityFacts) ----------
function New-Account { param([long]$Rid, [bool]$Enabled = $true, [bool]$Admin = $false, [bool]$Current = $false, [string]$Sid)
    [pscustomobject]@{ Sid = $(if ($Sid) { $Sid } else { "S-1-5-21-1-2-3-$Rid" }); Rid = $Rid; Enabled = $Enabled; IsAdmin = $Admin; IsCurrent = $Current } }

function New-AccountFacts {
    param([object[]]$Accounts, [bool]$DirectoryAdmin = $false, [int]$DirectoryCount = 0, [object]$ConsoleAdmin = $false, [string]$Error, [string]$MembersError)
    if ($null -eq $Accounts) { $Accounts = @((New-Account 500 -Enabled $false -Admin $true), (New-Account 501 -Enabled $false), (New-Account 1001 -Admin $true -Current $true)) }
    $facts = [pscustomobject]@{ Accounts = $Accounts; Joined = $DirectoryAdmin; DirectoryCount = $DirectoryCount; DirectoryAdmin = $DirectoryAdmin; ConsoleAdmin = $ConsoleAdmin; Error = $Error; MembersError = $MembersError }
    $facts | Add-Member -NotePropertyName Blocks -NotePropertyValue @{ Administrator = (Get-BuiltinAccountBlock -Kind Administrator -Facts $facts); Guest = (Get-BuiltinAccountBlock -Kind Guest -Facts $facts) } -PassThru
}

function New-SecurityFacts {
    param(
        [bool[]]$Firewall = @($true, $true, $true), [bool]$PolicyOff = $false, [object[]]$ThirdParty = @(),
        [object]$EnableLua = 1, [object]$Consent = 5,
        [object]$Smb1Feature = 2, [object]$Smb1Client = 2, [object]$Smb1Server = 2, [object]$Smb1Config = $false,
        [bool]$Rdp = $false, [bool]$Nla = $true, [bool]$NlaPolicy = $false,
        [bool]$AutoLogon = $false, [bool]$PasswordStored = $false, [object]$Hello = $null,
        $Accounts = (New-AccountFacts -ConsoleAdmin $false),
        [object]$AutoRunMachine = 255, [object]$AutoRunUser = $null, [bool]$DisableAutoplay = $false,
        [object]$InactivitySec = 600, $Saver = $null, [object]$SleepSec = 0, [object]$WakeLock = 1,
        [string[]]$Installed = @('Microsoft Edge', 'Windows Defender Antivirus Service', 'Remote Desktop Services')
    )
    $names = 'Domain', 'Private', 'Public'
    [pscustomobject]@{
        Firewall  = [pscustomobject]@{
            Profiles   = @(for ($i = 0; $i -lt 3; $i++) { [pscustomobject]@{ Name = $names[$i]; Enabled = $Firewall[$i]; PolicyOff = $PolicyOff -and -not $Firewall[$i] } })
            ThirdParty = $ThirdParty
        }
        Uac       = [pscustomobject]@{ EnableLUA = $EnableLua; ConsentPromptBehaviorAdmin = $Consent; PromptOnSecureDesktop = 1 }
        Smb1      = [pscustomobject]@{ Feature = $Smb1Feature; Client = $Smb1Client; Server = $Smb1Server; ServerConfig = $Smb1Config }
        Rdp       = [pscustomobject]@{ Enabled = $Rdp; Nla = $Nla; NlaPolicy = $NlaPolicy }
        AutoLogon = [pscustomobject]@{ Enabled = $AutoLogon; PasswordStored = $PasswordStored; Hello = $Hello }
        Accounts  = $Accounts
        AutoRun   = [pscustomobject]@{ Machine = $AutoRunMachine; User = $AutoRunUser; DisableAutoplay = $DisableAutoplay }
        Lock      = [pscustomobject]@{ InactivitySec = $InactivitySec; Saver = $Saver; SaverPolicy = $false; SleepSec = $SleepSec; WakeLock = $WakeLock }
        Installed = $Installed
        Errors    = @{}
    }
}

# Cards of a scan, plus the fixes offered on one card - like the app after a scan (LastScan holds the cards).
function Get-Sec { param($Facts, $Id) Get-Card (ConvertTo-SecurityResults -Facts $Facts) $Id }
function Get-SecFixes {
    param($Facts, $Id)
    $results = @(ConvertTo-SecurityResults -Facts $Facts)
    $script:LastScan = [pscustomobject]@{ Results = $results }
    try { @(Get-OfferedFixes -Result (Get-Card $results $Id) | ForEach-Object { $_.Id } | Sort-Object) -join ',' }
    finally { $script:LastScan = $null }
}

$script:SecurityFixIds = @('enableFirewall', 'enableUac', 'uacDefaultPrompt', 'disableSmb1', 'enableRdpNla', 'removeAutoLogon', 'disableBuiltinAdmin', 'disableGuest', 'disableAutoRun')

Describe 'Security: Windows Firewall' {
    It 'all profiles on = OK, profile names in the current language' {
        $card = Get-Sec (New-SecurityFacts) 'sec-0-firewall'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'summary' | Should Be 'On: Domain, Private, Public'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'summary' | Should Be 'Увімкнено: Домен, Приватна, Загальнодоступна' } finally { Set-Language -Code 'en' }
    }
    It 'Public off = Critical, only Private off = Warning; "Turn on Windows Firewall" offered for both' {
        $public = New-SecurityFacts -Firewall @($true, $true, $false)
        (Get-Sec $public 'sec-0-firewall').Severity | Should Be 'Critical'
        Get-SecFixes $public 'sec-0-firewall' | Should Be 'enableFirewall'
        $private = New-SecurityFacts -Firewall @($true, $false, $true)
        (Get-Sec $private 'sec-0-firewall').Severity | Should Be 'Warning'
        Get-SecFixes $private 'sec-0-firewall' | Should Be 'enableFirewall'
    }
    It 'all profiles off = Critical' { (Get-Sec (New-SecurityFacts -Firewall @($false, $false, $false)) 'sec-0-firewall').Severity | Should Be 'Critical' }
    It 'off, but another firewall is active = Info, nothing offered' {
        $facts = New-SecurityFacts -Firewall @($false, $false, $false) -ThirdParty @([pscustomobject]@{ Name = 'ESET Firewall'; Active = $true })
        $card = Get-Sec $facts 'sec-0-firewall'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'secFirewallThirdParty'
        Get-SecFixes $facts 'sec-0-firewall' | Should Be ''
    }
    It 'an INACTIVE other firewall does not count' {
        $facts = New-SecurityFacts -Firewall @($false, $false, $false) -ThirdParty @([pscustomobject]@{ Name = 'Old Firewall'; Active = $false })
        (Get-Sec $facts 'sec-0-firewall').TextKey | Should Be 'secFirewallOff'
    }
    It 'off by group policy = rated like any other off, no fix (the policy would switch it off again)' {
        $facts = New-SecurityFacts -Firewall @($false, $true, $true) -PolicyOff $true
        (Get-Sec $facts 'sec-0-firewall').TextKey | Should Be 'secFirewallPolicy'
        Get-SecFixes $facts 'sec-0-firewall' | Should Be ''
    }
    It 'the fix switches on each profile, changes no rule, and is never in "Fix all safe issues"' {
        $fix = $script:FixRegistry['enableFirewall']
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $fix)) | Should Be 'Set-NetFirewallProfile -Enabled True -Name Domain; Set-NetFirewallProfile -Enabled True -Name Private; Set-NetFirewallProfile -Enabled True -Name Public'
        Test-FixBatchSafe -Fix $fix | Should Be $false
        $fix.Risk | Should Be 'medium'
    }
}

Describe 'Security: UAC' {
    It 'Windows default = OK' { (Get-Sec (New-SecurityFacts) 'sec-1-uac').Severity | Should Be 'OK' }
    It 'UAC off (EnableLUA 0) = Critical, "Turn on UAC" offered, restart needed' {
        $facts = New-SecurityFacts -EnableLua 0
        (Get-Sec $facts 'sec-1-uac').Severity | Should Be 'Critical'
        Get-SecFixes $facts 'sec-1-uac' | Should Be 'enableUac'
        $script:FixRegistry['enableUac'].NeedsReboot | Should Be $true
    }
    It 'administrators never asked (ConsentPromptBehaviorAdmin 0) = Warning, no restart needed' {
        $facts = New-SecurityFacts -Consent 0
        (Get-Sec $facts 'sec-1-uac').Severity | Should Be 'Warning'
        Get-SecFixes $facts 'sec-1-uac' | Should Be 'uacDefaultPrompt'
        $script:FixRegistry['uacDefaultPrompt'].NeedsReboot | Should Be $false
    }
}

Describe 'Security: SMBv1' {
    It 'off / absent = OK' { (Get-Sec (New-SecurityFacts -Smb1Feature 3 -Smb1Client 3 -Smb1Server 3) 'sec-2-smb1').Severity | Should Be 'OK' }
    It 'client on = Warning (this PC: SMB1Protocol + client enabled, server disabled)' {
        $facts = New-SecurityFacts -Smb1Feature 1 -Smb1Client 1 -Smb1Server 2
        (Get-Sec $facts 'sec-2-smb1').Severity | Should Be 'Warning'
        Get-SecFixes $facts 'sec-2-smb1' | Should Be 'disableSmb1'
    }
    It 'server on = Critical (server component enabled, server accepts SMB1)' { (Get-Sec (New-SecurityFacts -Smb1Feature 1 -Smb1Server 1 -Smb1Config $true) 'sec-2-smb1').Severity | Should Be 'Critical' }
    It 'server component enabled, setting not readable = Critical (the component is really on)' {
        (Get-Sec (New-SecurityFacts -Smb1Feature 1 -Smb1Server 1 -Smb1Config $null) 'sec-2-smb1').Severity | Should Be 'Critical'
    }
    It 'server component installed, but the server refuses SMB1 (EnableSMB1Protocol off) = Info "installed, switched off", not Critical' {
        $card = Get-Sec (New-SecurityFacts -Smb1Feature 1 -Smb1Server 1 -Smb1Config $false) 'sec-2-smb1'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'secSmb1Disabled'
        Get-HealthScore -Results @($card) | Should Be 100
    }
    It 'EnableSMB1Protocol on, but the server component disabled / removed = not Critical (nothing listens)' {
        foreach ($state in 2, 3) {
            $card = Get-Sec (New-SecurityFacts -Smb1Feature $state -Smb1Client $state -Smb1Server $state -Smb1Config $true) 'sec-2-smb1'
            $card.Severity | Should Be 'OK'
            $card.TextKey | Should Be 'secSmb1Off'
        }
    }
    It 'SMB1 feature disabled (installed, state 2) = OK' {
        (Get-Sec (New-SecurityFacts -Smb1Feature 2 -Smb1Client 2 -Smb1Server 2) 'sec-2-smb1').Severity | Should Be 'OK'
    }
    It 'client only, server setting on but server component disabled = Warning (client), not Critical' {
        (Get-Sec (New-SecurityFacts -Smb1Feature 1 -Smb1Client 1 -Smb1Server 2 -Smb1Config $true) 'sec-2-smb1').Severity | Should Be 'Warning'
    }
    It 'older Windows (only the SMB1Protocol feature): enabled and server accepts SMB1 = Critical; server refuses = client Warning' {
        (Get-Sec (New-SecurityFacts -Smb1Feature 1 -Smb1Client $null -Smb1Server $null -Smb1Config $true) 'sec-2-smb1').Severity | Should Be 'Critical'
        (Get-Sec (New-SecurityFacts -Smb1Feature 1 -Smb1Client $null -Smb1Server $null -Smb1Config $false) 'sec-2-smb1').Severity | Should Be 'Warning'
    }
    It 'server configuration on (feature list empty, e.g. Windows Server) = Critical' {
        (Get-Sec (New-SecurityFacts -Smb1Feature $null -Smb1Client $null -Smb1Server $null -Smb1Config $true) 'sec-2-smb1').Severity | Should Be 'Critical'
    }
    It 'nothing readable = grey card, not "OK"' {
        $card = Get-Sec (New-SecurityFacts -Smb1Feature $null -Smb1Client $null -Smb1Server $null -Smb1Config $null) 'sec-2-error'
        $card.Severity | Should Be 'Unknown'
        Get-ResultText $card 'summary' | Should Match 'neither the SMB 1.0 feature'
    }
    It 'the fix removes the feature without restarting by itself, and says a restart is needed' {
        $fix = $script:FixRegistry['disableSmb1']
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $fix)) | Should Be 'Disable-WindowsOptionalFeature -FeatureName SMB1Protocol -NoRestart $true -Online $true'
        $fix.NeedsReboot | Should Be $true
        $fix.StillExplainKey | Should Be 'fixes.disableSmb1.blocked'
    }
}

Describe 'Security: Remote Desktop' {
    It 'off = OK' { (Get-Sec (New-SecurityFacts) 'sec-3-rdp').Severity | Should Be 'OK' }
    It 'on with NLA = Info, nothing offered' {
        $facts = New-SecurityFacts -Rdp $true -Nla $true
        (Get-Sec $facts 'sec-3-rdp').Severity | Should Be 'Info'
        Get-SecFixes $facts 'sec-3-rdp' | Should Be ''
    }
    It 'on without NLA = Warning, "Require NLA" offered' {
        $facts = New-SecurityFacts -Rdp $true -Nla $false
        (Get-Sec $facts 'sec-3-rdp').Severity | Should Be 'Warning'
        Get-SecFixes $facts 'sec-3-rdp' | Should Be 'enableRdpNla'
    }
    It 'NLA switched off by a group policy: not offered' { Get-SecFixes (New-SecurityFacts -Rdp $true -Nla $false -NlaPolicy $true) 'sec-3-rdp' | Should Be '' }
    It 'PC Scanner never switches Remote Desktop itself off (that could cut off a remote engineer)' {
        @($script:FixRegistry.Values | ForEach-Object { $_.Steps } | Where-Object { [string]$_.Action -match 'Rdp' -or [string]$_.Cmdlet -match 'Rdp' }).Action | Should Be 'Set-RdpNla'
    }
}

Describe 'Security: automatic sign-in' {
    $cases = @(
        @{ Name = 'off = OK'; Auto = $false; Stored = $false; Expected = 'OK'; Key = 'secAutoLogonOff' }
        @{ Name = 'on = Warning'; Auto = $true; Stored = $false; Expected = 'Warning'; Key = 'secAutoLogon' }
        @{ Name = 'on with a stored password = Critical'; Auto = $true; Stored = $true; Expected = 'Critical'; Key = 'secAutoLogonPassword' }
        @{ Name = 'off, but an old password is still stored = Warning'; Auto = $false; Stored = $true; Expected = 'Warning'; Key = 'secAutoLogonLeftover' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $facts = New-SecurityFacts -AutoLogon $c.Auto -PasswordStored $c.Stored
            $card = Get-Sec $facts 'sec-4-autologon'
            $card.Severity | Should Be $c.Expected
            $card.TextKey | Should Be $c.Key
            Get-SecFixes $facts 'sec-4-autologon' | Should Be $(if ($c.Expected -eq 'OK') { '' } else { 'removeAutoLogon' })
        }
    }
    It 'password size not readable ($null) is never taken for a stored password: auto sign-in on = Warning, off = OK' {
        $facts = New-SecurityFacts -AutoLogon $true; $facts.AutoLogon.PasswordStored = $null
        (Get-Sec $facts 'sec-4-autologon').Severity | Should Be 'Warning'
        $facts = New-SecurityFacts -AutoLogon $false; $facts.AutoLogon.PasswordStored = $null
        (Get-Sec $facts 'sec-4-autologon').Severity | Should Be 'OK'
    }
    It 'Windows Hello (PIN / biometrics) with the AutoAdminLogon flag and no stored password = Info, not a Warning (en and uk)' {
        $facts = New-SecurityFacts -AutoLogon $true -PasswordStored $false -Hello $true
        $card = Get-Sec $facts 'sec-4-autologon'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'secAutoLogonHello'
        Get-ResultText $card 'title' | Should Be 'Sign-in with Windows Hello (PIN / biometrics)'
        Get-HealthScore -Results @($card) | Should Be 100
        Get-SecFixes $facts 'sec-4-autologon' | Should Be ''       # Info: no fix button (fixes are offered on problems only)
        Get-ResultText $card 'next' | Should Not Match 'tool:'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'title' | Should Be 'Вхід через Windows Hello (PIN / біометрія)' } finally { Set-Language -Code 'en' }
    }
    It 'real problem: auto sign-in with a stored password stays Critical, also with Windows Hello' {
        (Get-Sec (New-SecurityFacts -AutoLogon $true -PasswordStored $true -Hello $true) 'sec-4-autologon').Severity | Should Be 'Critical'
    }
    It 'real problem: auto sign-in without Hello, or Hello not known, stays a Warning' {
        (Get-Sec (New-SecurityFacts -AutoLogon $true -Hello $false) 'sec-4-autologon').Severity | Should Be 'Warning'
        (Get-Sec (New-SecurityFacts -AutoLogon $true -Hello $null) 'sec-4-autologon').Severity | Should Be 'Warning'
        $facts = New-SecurityFacts -AutoLogon $true -Hello $true; $facts.AutoLogon.PasswordStored = $null     # password size not readable
        (Get-Sec $facts 'sec-4-autologon').Severity | Should Be 'Warning'
    }
    It 'Windows Hello without the AutoAdminLogon flag = OK, as before' {
        (Get-Sec (New-SecurityFacts -AutoLogon $false -Hello $true) 'sec-4-autologon').TextKey | Should Be 'secAutoLogonOff'
    }
    It 'facts from an older scan without Hello = as before (Warning)' {
        $facts = New-SecurityFacts -AutoLogon $true
        $facts.AutoLogon = [pscustomobject]@{ Enabled = $true; PasswordStored = $false }
        (Get-Sec $facts 'sec-4-autologon').Severity | Should Be 'Warning'
    }
    It 'real auto sign-in with a password (a kiosk) can be accepted as "my setting" - with the extra warning' {
        $card = Get-Sec (New-SecurityFacts -AutoLogon $true -PasswordStored $true) 'sec-4-autologon'
        $card.Source = 'Live'
        Test-CanAcknowledge -Result $card | Should Be $true
        Test-AcknowledgeNeedsWarning -Result $card | Should Be $true
    }
}

Describe 'Security: auto sign-in collector reads only the SIZE of DefaultPassword, never the password' {
    function New-WinlogonKey { param([string]$Auto, [string[]]$Names)
        $k = [pscustomobject]@{ Auto = $Auto; Names = $Names }
        $k | Add-Member -MemberType ScriptMethod -Name GetValue -Value { param($n) if ($n -eq 'AutoAdminLogon') { $this.Auto } else { throw "read of $n" } }
        $k | Add-Member -MemberType ScriptMethod -Name GetValueNames -Value { $this.Names } -PassThru
    }
    $cases = @(
        @{ Name = 'AutoAdminLogon 1 + empty DefaultPassword (2 bytes) = no password stored, Warning, not Critical'; Auto = '1'; Names = @('AutoAdminLogon', 'DefaultPassword'); Size = 2; Stored = $false; Expected = 'Warning' }
        @{ Name = 'AutoAdminLogon 1 + empty DefaultPassword (0 bytes) = Warning';                                    Auto = '1'; Names = @('AutoAdminLogon', 'DefaultPassword'); Size = 0; Stored = $false; Expected = 'Warning' }
        @{ Name = 'AutoAdminLogon 0 + empty DefaultPassword left behind = OK, nothing to fix';                       Auto = '0'; Names = @('AutoAdminLogon', 'DefaultPassword'); Size = 2; Stored = $false; Expected = 'OK' }
        @{ Name = 'AutoAdminLogon 1 + non-empty DefaultPassword = Critical (real auto sign-in)';                     Auto = '1'; Names = @('AutoAdminLogon', 'DefaultPassword'); Size = 18; Stored = $true; Expected = 'Critical' }
        @{ Name = 'AutoAdminLogon 0 + non-empty DefaultPassword left behind = Warning';                              Auto = '0'; Names = @('AutoAdminLogon', 'DefaultPassword'); Size = 18; Stored = $true; Expected = 'Warning' }
        @{ Name = 'no DefaultPassword value at all, auto sign-in on = Warning';                                      Auto = '1'; Names = @('AutoAdminLogon'); Size = $null; Stored = $false; Expected = 'Warning' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            Mock Get-Item { New-WinlogonKey -Auto $c.Auto -Names $c.Names }
            Mock Get-RegistryValueSize { $c.Size }
            $auto = Get-AutoLogonFacts
            $auto.PasswordStored | Should Be $c.Stored
            (Get-Sec (New-SecurityFacts -AutoLogon ($c.Auto -eq '1') -PasswordStored $c.Stored) 'sec-4-autologon').Severity | Should Be $c.Expected
        }
    }
    It 'AutoAdminLogon 1: Hello is looked up for the auto sign-in account (DefaultUserName)' {
        Mock Get-Item { New-WinlogonKey -Auto '1' -Names @('AutoAdminLogon') }
        Mock Get-AutoLogonAccountSid { 'S-1-5-21-1-2-3-1001' }
        Mock Test-WindowsHelloAccount { $Sid -eq 'S-1-5-21-1-2-3-1001' }
        (Get-AutoLogonFacts).Hello | Should Be $true
    }
    It 'AutoAdminLogon 1, account without Hello = $false' {
        Mock Get-Item { New-WinlogonKey -Auto '1' -Names @('AutoAdminLogon') }
        Mock Test-WindowsHelloAccount { $false }
        Mock Get-AutoLogonAccountSid { 'S-1-5-21-1-2-3-1001' }
        (Get-AutoLogonFacts).Hello | Should Be $false
    }
    It 'AutoAdminLogon 1, account not known = $null (not assumed)' {
        Mock Get-Item { New-WinlogonKey -Auto '1' -Names @('AutoAdminLogon') }
        Mock Get-AutoLogonAccountSid { $null }
        (Get-AutoLogonFacts).Hello | Should BeNullOrEmpty
    }
    It 'AutoAdminLogon 1, the lookup fails = $null, the rest of the facts still there' {
        Mock Get-Item { New-WinlogonKey -Auto '1' -Names @('AutoAdminLogon') }
        Mock Get-AutoLogonAccountSid { throw 'no access' }
        $auto = Get-AutoLogonFacts
        $auto.Hello | Should BeNullOrEmpty
        $auto.Enabled | Should Be $true
    }
    It 'AutoAdminLogon 0: Hello is not looked up at all' {
        Mock Get-Item { New-WinlogonKey -Auto '0' -Names @('AutoAdminLogon') }
        Mock Get-AutoLogonAccountSid { throw 'must not be called' }
        (Get-AutoLogonFacts).Hello | Should BeNullOrEmpty
        Assert-MockCalled Get-AutoLogonAccountSid -Times 0 -Scope It
    }
    It 'size not readable = $null (unknown), not "stored"' {
        Mock Get-Item { New-WinlogonKey -Auto '1' -Names @('DefaultPassword') }
        Mock Get-RegistryValueSize { $null }
        (Get-AutoLogonFacts).PasswordStored | Should BeNullOrEmpty
    }
}

Describe 'Security: registry value size without its data (real registry, no mocks)' {
    It 'Get-RegistryValueSize reads the size of a real value without its data, and $null for a missing one' {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\Windows NT\CurrentVersion')
        $name = [string]$key.GetValue('ProductName')
        Get-RegistryValueSize -Key $key -Name 'ProductName' | Should Be (2 * $name.Length + 2)
        Get-RegistryValueSize -Key $key -Name 'NoSuchValue-PCScannerTest' | Should BeNullOrEmpty
    }
}

Describe 'Security: lockout check before disabling built-in Administrator / Guest (Get-BuiltinAccountBlock)' {
    $cases = @(
        @{ Name = 'Administrator: another enabled local admin exists = allowed'
           Accounts = @((New-Account 500 -Admin $true), (New-Account 1001 -Admin $true -Current $true)); Kind = 'Administrator'; Expected = $null }
        @{ Name = 'Administrator: it is the ONLY administrator = blocked (lockout risk)'
           Accounts = @((New-Account 500 -Admin $true), (New-Account 1001 -Current $true)); Kind = 'Administrator'; Expected = 'noOtherAdmin' }
        @{ Name = 'Administrator: the other admin exists but is DISABLED = blocked'
           Accounts = @((New-Account 500 -Admin $true), (New-Account 1002 -Enabled $false -Admin $true), (New-Account 1001 -Current $true)); Kind = 'Administrator'; Expected = 'noOtherAdmin' }
        @{ Name = 'Administrator: no other local admin, but domain / Entra admins in the group = allowed'
           Accounts = @((New-Account 500 -Admin $true), (New-Account 1001 -Current $true)); Kind = 'Administrator'; Directory = $true; Expected = $null }
        @{ Name = 'Administrator: signed in WITH it = blocked, even when other admins exist'
           Accounts = @((New-Account 500 -Admin $true -Current $true), (New-Account 1001 -Admin $true)); Kind = 'Administrator'; Expected = 'signedIn' }
        @{ Name = 'Guest: an enabled administrator exists = allowed'
           Accounts = @((New-Account 500 -Enabled $false -Admin $true), (New-Account 501), (New-Account 1001 -Admin $true -Current $true)); Kind = 'Guest'; Expected = $null }
        @{ Name = 'Guest: no enabled administrator at all = blocked'
           Accounts = @((New-Account 500 -Enabled $false -Admin $true), (New-Account 501), (New-Account 1001 -Current $true)); Kind = 'Guest'; Expected = 'noOtherAdmin' }
        @{ Name = 'Guest: signed in as Guest = blocked'
           Accounts = @((New-Account 501 -Current $true), (New-Account 1001 -Admin $true)); Kind = 'Guest'; Expected = 'signedIn' }
        @{ Name = 'account not found = blocked (never guessed)'
           Accounts = @((New-Account 1001 -Admin $true -Current $true)); Kind = 'Administrator'; Expected = 'unknown' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $facts = [pscustomobject]@{ Accounts = $c.Accounts; DirectoryAdmin = [bool]$c.Directory; Error = $null; MembersError = $null }
            Get-BuiltinAccountBlock -Kind $c.Kind -Facts $facts | Should Be $c.Expected
        }
    }
    It 'the Administrators group could not be read = blocked' {
        $facts = [pscustomobject]@{ Accounts = @((New-Account 500 -Admin $true), (New-Account 1001 -Admin $true)); DirectoryAdmin = $false; Error = $null; MembersError = 'Access denied' }
        Get-BuiltinAccountBlock -Kind Administrator -Facts $facts | Should Be 'unknown'
    }
}

Describe 'Security: built-in accounts card and fixes' {
    It 'both disabled = OK, nothing offered' { (Get-Sec (New-SecurityFacts) 'sec-5-builtin').Severity | Should Be 'OK' }
    It 'built-in Administrator enabled + another admin = Warning, "Disable the built-in Administrator" offered' {
        $accounts = New-AccountFacts -Accounts @((New-Account 500 -Admin $true), (New-Account 501 -Enabled $false), (New-Account 1001 -Admin $true -Current $true))
        $facts = New-SecurityFacts -Accounts $accounts
        (Get-Sec $facts 'sec-5-builtin').Severity | Should Be 'Warning'
        Get-SecFixes $facts 'sec-5-builtin' | Should Be 'disableBuiltinAdmin'
    }
    It 'built-in Administrator is the only admin: fix NOT offered, the card explains the lockout risk' {
        $accounts = New-AccountFacts -Accounts @((New-Account 500 -Admin $true), (New-Account 1001 -Current $true))
        $facts = New-SecurityFacts -Accounts $accounts
        $card = Get-Sec $facts 'sec-5-builtin'
        $card.Severity | Should Be 'Warning'
        Get-SecFixes $facts 'sec-5-builtin' | Should Be ''
        Get-ResultText $card 'details' | Should Match 'no other enabled administrator account.*lockout risk'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'details' | Should Match 'ризик блокування' } finally { Set-Language -Code 'en' }
    }
    It 'signed in with the built-in Administrator: fix NOT offered, the card says why' {
        $accounts = New-AccountFacts -Accounts @((New-Account 500 -Admin $true -Current $true), (New-Account 1001 -Admin $true))
        $facts = New-SecurityFacts -Accounts $accounts
        Get-SecFixes $facts 'sec-5-builtin' | Should Be ''
        Get-ResultText (Get-Sec $facts 'sec-5-builtin') 'details' | Should Match 'you are signed in with it'
    }
    It 'Guest and Administrator enabled with another admin: both fixes offered, each on its own button' {
        $accounts = New-AccountFacts -Accounts @((New-Account 500 -Admin $true), (New-Account 501), (New-Account 1001 -Admin $true -Current $true))
        Get-SecFixes (New-SecurityFacts -Accounts $accounts) 'sec-5-builtin' | Should Be 'disableBuiltinAdmin,disableGuest'
    }
    It 'Guest enabled but no enabled administrator: Guest fix NOT offered either' {
        $accounts = New-AccountFacts -Accounts @((New-Account 500 -Enabled $false -Admin $true), (New-Account 501), (New-Account 1001 -Current $true))
        Get-SecFixes (New-SecurityFacts -Accounts $accounts) 'sec-5-builtin' | Should Be ''
    }
    It 'local accounts unreadable = grey card' {
        (Get-Sec (New-SecurityFacts -Accounts (New-AccountFacts -Error 'Access denied')) 'sec-5-error').Severity | Should Be 'Unknown'
    }
}

Describe 'Security: the disable action checks the lockout rule again right before changing anything' {
    It 'blocked at run time (another admin was removed after the scan): throws, Disable-LocalUser is never called' {
        Mock Get-LocalAccountFacts { [pscustomobject]@{ Accounts = @((New-Account 500 -Admin $true), (New-Account 1001 -Current $true)); DirectoryAdmin = $false; Error = $null; MembersError = $null } }
        Mock Disable-LocalUser { }
        { Disable-BuiltinAccount -Kind Administrator } | Should Throw 'lockout risk'
        Assert-MockCalled Disable-LocalUser -Times 0 -Exactly -Scope It
    }
    It 'signed in with it at run time: throws, nothing disabled' {
        Mock Get-LocalAccountFacts { [pscustomobject]@{ Accounts = @((New-Account 500 -Admin $true -Current $true), (New-Account 1001 -Admin $true)); DirectoryAdmin = $false; Error = $null; MembersError = $null } }
        Mock Disable-LocalUser { }
        { Disable-BuiltinAccount -Kind Administrator } | Should Throw 'signed in'
        Assert-MockCalled Disable-LocalUser -Times 0 -Exactly -Scope It
    }
    It 'safe: disables exactly the account with RID 500 (by SID, never by name)' {
        Mock Get-LocalAccountFacts { [pscustomobject]@{ Accounts = @((New-Account 500 -Admin $true -Sid 'S-1-5-21-9-9-9-500'), (New-Account 1001 -Admin $true -Current $true)); DirectoryAdmin = $false; Error = $null; MembersError = $null } }
        Mock Disable-LocalUser { }
        Disable-BuiltinAccount -Kind Administrator | Should Match 'disabled'
        Assert-MockCalled Disable-LocalUser -Times 1 -Exactly -Scope It -ParameterFilter { [string]$SID -eq 'S-1-5-21-9-9-9-500' }
    }
    It 'already disabled: nothing is changed' {
        Mock Get-LocalAccountFacts { [pscustomobject]@{ Accounts = @((New-Account 501 -Enabled $false), (New-Account 1001 -Admin $true -Current $true)); DirectoryAdmin = $false; Error = $null; MembersError = $null } }
        Mock Disable-LocalUser { }
        Disable-BuiltinAccount -Kind Guest | Should Match 'already disabled'
        Assert-MockCalled Disable-LocalUser -Times 0 -Exactly -Scope It
    }
}

Describe 'Security: administrator for daily work (Cyber Essentials)' {
    It 'Work: user at the screen is an admin = Warning (nothing to fix automatically)' {
        $facts = New-SecurityFacts -Accounts (New-AccountFacts -ConsoleAdmin $true)
        (Get-Sec $facts 'sec-6-admins').Severity | Should Be 'Warning'
        Get-SecFixes $facts 'sec-6-admins' | Should Be ''
    }
    It 'standard user = OK, counts only' {
        $card = Get-Sec (New-SecurityFacts -Accounts (New-AccountFacts -ConsoleAdmin $false)) 'sec-6-admins'
        $card.Severity | Should Be 'OK'
        $card.TextArgs.count | Should Be 1
    }
    It 'nobody at the screen = Info' { (Get-Sec (New-SecurityFacts -Accounts (New-AccountFacts -ConsoleAdmin $null)) 'sec-6-admins').Severity | Should Be 'Info' }
}

Describe 'Security: AutoRun / AutoPlay' {
    It 'policy "Turn off AutoPlay" for all drives = OK' { (Get-Sec (New-SecurityFacts -AutoRunMachine 255) 'sec-7-autorun').Severity | Should Be 'OK' }
    It 'Windows default (0x91: USB sticks and CDs not covered) = Info, not a warning on its own' {
        $facts = New-SecurityFacts -AutoRunMachine 0x91
        (Get-Sec $facts 'sec-7-autorun').Severity | Should Be 'Info'
    }
    It 'nothing set (the Windows default) = Info' { (Get-Sec (New-SecurityFacts -AutoRunMachine $null) 'sec-7-autorun').Severity | Should Be 'Info' }
    It 'AutoPlay switched off in Settings = OK' { (Get-Sec (New-SecurityFacts -AutoRunMachine $null -DisableAutoplay $true) 'sec-7-autorun').Severity | Should Be 'OK' }
    It 'the machine policy wins over the user one' { (Get-Sec (New-SecurityFacts -AutoRunMachine 0x91 -AutoRunUser 255) 'sec-7-autorun').TextKey | Should Be 'secAutoRunOn' }
}

Describe 'Security: lock after inactivity (Cyber Essentials)' {
    It 'the limit comes from thresholds.json (security.screenLockMaxMinutes = 15)' { Get-Threshold 'security.screenLockMaxMinutes' | Should Be 15 }
    It 'machine inactivity limit 10 min = OK' { (Get-Sec (New-SecurityFacts -InactivitySec 600) 'sec-8-lock').Severity | Should Be 'OK' }
    It 'machine inactivity limit 30 min = Warning "only after 30 min"' {
        $card = Get-Sec (New-SecurityFacts -InactivitySec 1800) 'sec-8-lock'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'secLockLong'
    }
    It 'password-protected screen saver after 5 min = OK' {
        $saver = [pscustomobject]@{ Active = $true; Secure = $true; TimeoutSec = 300; HasSaver = $true }
        (Get-Sec (New-SecurityFacts -InactivitySec $null -Saver $saver) 'sec-8-lock').Severity | Should Be 'OK'
    }
    It 'screen saver WITHOUT password does not count' {
        $saver = [pscustomobject]@{ Active = $true; Secure = $false; TimeoutSec = 300; HasSaver = $true }
        (Get-Sec (New-SecurityFacts -InactivitySec $null -Saver $saver) 'sec-8-lock').TextKey | Should Be 'secLockNone'
    }
    It 'sleep after 15 min with sign-in on wake-up = OK (this PC)' {
        $card = Get-Sec (New-SecurityFacts -InactivitySec $null -SleepSec 900 -WakeLock 1) 'sec-8-lock'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'summary' | Should Be 'Locks after 15 min (sleep with sign-in required on wake-up)'
    }
    It 'sleep without sign-in on wake-up does not count' { (Get-Sec (New-SecurityFacts -InactivitySec $null -SleepSec 900 -WakeLock 0) 'sec-8-lock').TextKey | Should Be 'secLockNone' }
    It 'nothing locks = Warning, lock screen settings offered (opens Settings only)' {
        $facts = New-SecurityFacts -InactivitySec $null
        (Get-Sec $facts 'sec-8-lock').Severity | Should Be 'Warning'
        Get-SecFixes $facts 'sec-8-lock' | Should Be 'openLockScreenSettings'
        $script:FixRegistry['openLockScreenSettings'].Kind | Should Be 'Open'
    }
}

Describe 'Security: remote-access programs (Cyber Essentials)' {
    It 'none = OK (Windows'' own Remote Desktop services are not counted)' { (Get-Sec (New-SecurityFacts) 'sec-9-remote').Severity | Should Be 'OK' }
    It 'AnyDesk and TeamViewer found = Warning, listed by product name' {
        $card = Get-Sec (New-SecurityFacts -Installed @('AnyDesk', 'TeamViewer 15', 'TeamViewer', 'Microsoft Edge')) 'sec-9-remote'
        $card.Severity | Should Be 'Warning'
        $card.TextArgs.list | Should Be 'AnyDesk, TeamViewer'
    }
    It 'services count too (ScreenConnect client)' { (Get-Sec (New-SecurityFacts -Installed @('ScreenConnect Client (1a2b3c)')) 'sec-9-remote').TextArgs.list | Should Be 'ConnectWise ScreenConnect' }
}

Describe 'Security: Home / Work profile' {
    $problems = @{
        Accounts       = (New-AccountFacts -ConsoleAdmin $true)
        AutoRunMachine = $null
        InactivitySec  = $null
        Installed      = @('AnyDesk')
        Firewall       = @($false, $false, $false)
        EnableLua      = 0
        Smb1Server     = 1
        Smb1Config     = $true          # the server really accepts SMB1
    }
    It 'Work: the Cyber Essentials-only cards are Warnings' {
        $results = @(ConvertTo-SecurityResults -Facts (New-SecurityFacts @problems))
        foreach ($id in 'sec-6-admins', 'sec-8-lock', 'sec-9-remote') { (Get-Card $results $id).Severity | Should Be 'Warning' }
        (Get-Card $results 'sec-7-autorun').Severity | Should Be 'Info'      # the Windows default: never a warning on its own
    }
    It 'Home: the same cards (admin for daily work, AutoRun, screen lock, remote tools) are Info' {
        $script:Profile = 'home'
        try {
            $results = @(ConvertTo-SecurityResults -Facts (New-SecurityFacts @problems))
            foreach ($id in 'sec-6-admins', 'sec-7-autorun', 'sec-8-lock', 'sec-9-remote') { (Get-Card $results $id).Severity | Should Be 'Info' }
        }
        finally { $script:Profile = 'work' }
    }
    It 'Home: real security problems stay the same (firewall off, UAC off, SMBv1 server)' {
        $script:Profile = 'home'
        try {
            $results = @(ConvertTo-SecurityResults -Facts (New-SecurityFacts @problems))
            (Get-Card $results 'sec-0-firewall').Severity | Should Be 'Critical'
            (Get-Card $results 'sec-1-uac').Severity | Should Be 'Critical'
            (Get-Card $results 'sec-2-smb1').Severity | Should Be 'Critical'
        }
        finally { $script:Profile = 'work' }
    }
    It 'Home: AutoRun is Info, so its fix is not offered' {
        $script:Profile = 'home'
        try { Get-SecFixes (New-SecurityFacts -AutoRunMachine $null) 'sec-7-autorun' | Should Be '' } finally { $script:Profile = 'work' }
    }
    It 'the check is re-rated on a profile switch' { @($script:CheckRegistry | Where-Object { $_.Id -eq 'security' })[0].ProfileAware | Should Be $true }
}

Describe 'Security: every fix needs a decision' {
    foreach ($id in $script:SecurityFixIds) {
        It "$id is never in ""Fix all safe issues"", has a plain-language warning and medium risk" {
            $fix = $script:FixRegistry[$id]
            Test-FixBatchSafe -Fix $fix | Should Be $false
            $fix.BatchSafe | Should Be $false
            $fix.Risk | Should Be 'medium'
            $fix.NoteKey | Should Be "fixes.$id.note"
            Get-Text -Key $fix.NoteKey | Should Match 'What could stop working'
            Set-Language -Code 'uk'
            try { Get-Text -Key $fix.NoteKey | Should Match 'Що може перестати працювати' } finally { Set-Language -Code 'en' }
        }
    }
    It 'a restart is announced exactly for UAC on and SMBv1 off' {
        (@($script:SecurityFixIds | Where-Object { $script:FixRegistry[$_].NeedsReboot }) -join ',') | Should Be 'enableUac,disableSmb1'
    }
    It 'the whole category is on the batch never-list (even a fix flagged -BatchSafe by mistake stays out)' {
        $copy = $script:FixRegistry['flushDns'].PSObject.Copy()
        $copy.CheckId = 'security'
        Test-FixBatchSafe -Fix $copy | Should Be $false
    }
    It 'plan: every security problem goes to "Needs your decision", none to the batch' {
        $accounts = New-AccountFacts -Accounts @((New-Account 500 -Admin $true), (New-Account 501), (New-Account 1001 -Admin $true -Current $true))
        $facts = New-SecurityFacts -Firewall @($false, $true, $true) -EnableLua 0 -Smb1Feature 1 -Smb1Client 1 -Rdp $true -Nla $false -AutoLogon $true -Accounts $accounts -AutoRunMachine $null
        $results = @(ConvertTo-SecurityResults -Facts $facts)
        $script:LastScan = [pscustomobject]@{ Results = $results }
        try {
            $plan = Get-FixPlan -Results $results
            @($plan.Safe).Count | Should Be 0
            (@($plan.Decide | ForEach-Object { $_.Fix.Id } | Sort-Object) -join ',') | Should Be 'disableBuiltinAdmin,disableGuest,disableSmb1,enableFirewall,enableRdpNla,enableUac,removeAutoLogon'      # AutoRun on is Info (the Windows default): no fix in the plan
        }
        finally { $script:LastScan = $null }
    }
    It 'Quick tools show a security fix only when the last scan offers it' {
        $script:LastScan = $null
        Test-FixAvailable -Fix $script:FixRegistry['disableSmb1'] | Should Be $false
        $script:LastScan = [pscustomobject]@{ Results = @(ConvertTo-SecurityResults -Facts (New-SecurityFacts)) }
        try { Test-FixAvailable -Fix $script:FixRegistry['disableSmb1'] | Should Be $false } finally { $script:LastScan = $null }
        $script:LastScan = [pscustomobject]@{ Results = @(ConvertTo-SecurityResults -Facts (New-SecurityFacts -Smb1Feature 1 -Smb1Client 1)) }
        try { Test-FixAvailable -Fix $script:FixRegistry['disableSmb1'] | Should Be $true } finally { $script:LastScan = $null }
    }
    It 'every action and cmdlet the fixes use is allowlisted in the runner' {
        foreach ($id in $script:SecurityFixIds) {
            foreach ($step in $script:FixRegistry[$id].Steps) {
                if ($step.Action) { $AllowedActions -contains $step.Action | Should Be $true }
                if ($step.Cmdlet) { $AllowedCmdlets -contains $step.Cmdlet | Should Be $true }
            }
        }
    }
}

Describe 'Security: privacy (counts and flags only)' {
    It 'the facts sent to the window carry no SIDs' {
        Mock Get-LocalAccountFacts { [pscustomobject]@{ Accounts = @((New-Account 500 -Admin $true), (New-Account 1001 -Admin $true -Current $true)); Joined = $false; DirectoryCount = 0; DirectoryAdmin = $false; ConsoleAdmin = $true; Error = $null; MembersError = $null } }
        $facts = Get-AccountFactsForScan
        @($facts.Accounts | Where-Object { $_.PSObject.Properties['Sid'] }).Count | Should Be 0
        ($facts | ConvertTo-Json -Depth 5) | Should Not Match 'S-1-5-21'
        $facts.Blocks.Administrator | Should Be $null      # decided with the SIDs, before they were dropped
    }
    It 'no card text argument holds a SID or an account name' {
        $accounts = New-AccountFacts -Accounts @((New-Account 500 -Admin $true), (New-Account 501), (New-Account 1001 -Admin $true -Current $true))
        foreach ($card in @(ConvertTo-SecurityResults -Facts (New-SecurityFacts -Accounts $accounts))) {
            (@($card.TextArgs.Values | ForEach-Object { [string]$_ }) -join ' ') | Should Not Match 'S-1-5-|S-1-12-'
        }
    }
    It 'the auto sign-in password is never read: only the value names are listed' {
        foreach ($file in 'src\checks\Security.Collect.ps1', 'src\fixes\Fix.Run.ps1') {
            $text = Get-Content (Join-Path $script:RepoRoot $file) -Raw
            $text | Should Not Match "GetValue\(\s*'DefaultPassword'"
            $text | Should Not Match "Get-ItemProperty[^\r\n]*Winlogon"
        }
    }
}

# Every state, from what Windows reports to the score, the "my setting" button and the fix. The rule:
#   off + another ACTIVE firewall = Info, 0 points, can be "my setting"
#   off without one = never "my setting": Critical when Public (untrusted) is off, Warning when only Private / Domain are
Describe 'Firewall off: excused only by ANOTHER ACTIVE firewall, rated by the network category' {
    $saved = @{ Profile = $script:Profile; Last = $script:LastScan; Ack = $script:Paths.Acknowledged }
    $script:Paths.Acknowledged = Join-Path $TestDrive 'ack-firewall.json'
    Mock Get-Service -ParameterFilter { $Name -eq 'mpssvc' } {
        $case = $global:FwCase
        if ($case.Service -eq 'absent') { Write-Error -Message 'no such service' -ErrorId 'NoServiceFoundForGivenName' -ErrorAction Stop }
        if ($case.Service -eq 'unreadable') { throw 'Access denied' }
        [pscustomobject]@{ Status = $(if ($case.Service) { $case.Service } else { 'Running' }) }
    }
    Mock Get-NetFirewallProfile {
        $case = $global:FwCase
        if ($case.Service -in 'Stopped', 'absent' -or $case.ReadFails) { throw 'There are no more endpoints available from the endpoint mapper.' }
        if ($case.NoProfiles) { return }
        foreach ($name in 'Domain', 'Private', 'Public') {
            [pscustomobject]@{ Name = $name; Enabled = $(if ($case.Off -contains $name) { 'False' } else { 'True' }) }
        }
    }
    Mock Get-SecurityRegValue {
        foreach ($name in @($global:FwCase.PolicyOff | Where-Object { $_ })) { if ("$Path" -like "*\${name}Profile") { return 0 } }
    }
    Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_ComputerSystem' } {
        if ($null -eq $global:FwCase.InDomain) { throw 'not known' }
        [pscustomobject]@{ PartOfDomain = $global:FwCase.InDomain }
    }
    Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'FirewallProduct' } {
        $other = { param($State) [pscustomobject]@{ displayName = 'Contoso Firewall'; productState = $State; pathToSignedProductExe = 'C:\Contoso\fw.exe' } }
        switch ($global:FwCase.Other) {
            'on'         { & $other 0x041000 }
            'on 0x11'    { & $other 0x061100 }
            'off'        { & $other 0x040000 }
            'snoozed'    { & $other 0x042000 }
            'expired'    { & $other 0x043000 }
            'expired 0x31' { & $other 0x063100 }
            'one of two' { & $other 0x040000; & $other 0x041000 }
            'windows'    { [pscustomobject]@{ displayName = 'Windows Firewall'; productState = 0x061100; pathToSignedProductExe = '%windir%\system32\firewall.cpl' } }
            'unreadable' { throw 'Invalid namespace' }
        }
    }
    $scanFirewall = {
        $facts = New-SecurityFacts
        try { $facts.Firewall = Get-FirewallFacts } catch { $facts.Errors['firewall'] = $_.Exception.Message }
        @(ConvertTo-SecurityResults -Facts $facts | Where-Object { $_.Id -like 'sec-0*' })
    }
    # what must be true of a card of that kind, whatever led to it
    $verify = {
        param($Results, [string]$Key, [string]$Severity)
        $Results.Count | Should Be 1
        $card = $Results[0]
        $card.TextKey | Should Be $Key
        $card.Severity | Should Be $Severity
        Get-HealthScore -Results $Results | Should Be (@{ OK = 100; Info = 100; Unknown = 100; Warning = 96; Critical = 85 }[$Severity])
        $script:LastScan = [pscustomobject]@{ Results = $Results }
        $fix = $script:FixRegistry['enableFirewall']
        Test-FixAvailable -Fix $fix | Should Be ($Key -eq 'secFirewallOff')
        (@(Get-OfferedFixes -Result $card | ForEach-Object Id) -contains 'enableFirewall') | Should Be ($Key -eq 'secFirewallOff')
        Test-CanAcknowledge -Result $card | Should Be ($Key -eq 'secFirewallThirdParty')
        if ($Key -eq 'secFirewallThirdParty') {
            Test-AcknowledgeNeedsWarning -Result $card | Should Be $false
        }
        elseif ($Key -in 'secFirewallOff', 'secFirewallPolicy', 'secFirewallStopped') {
            # no record silences it: not one for this key, not one given while the other firewall was still active
            $records = foreach ($recorded in $Key, 'secFirewallOff', 'secFirewallThirdParty') {
                foreach ($sev in 'Critical', 'Warning', 'Info') { [pscustomobject]@{ id = 'sec-0-firewall'; key = $recorded; sev = $sev } }
            }
            $again = @(Apply-Acknowledgements -Results $Results -Records @($records))[0]
            $again.Severity | Should Be $Severity
            [bool]$again.Acknowledged | Should Be $false
        }
    }
    $offSets = @(
        @{ Off = @() }
        @{ Off = @('Domain') }
        @{ Off = @('Private') }
        @{ Off = @('Public') }
        @{ Off = @('Domain', 'Private') }
        @{ Off = @('Domain', 'Public') }
        @{ Off = @('Private', 'Public') }
        @{ Off = @('Domain', 'Private', 'Public') }
    )
    try {
        # the whole table: 8 off-sets x 3 domain states x 10 Security Center answers, in both PC profiles
        foreach ($set in $offSets) {
            foreach ($inDomain in $true, $false, $null) {
                foreach ($other in 'none', 'on', 'on 0x11', 'one of two', 'off', 'snoozed', 'expired', 'expired 0x31', 'windows', 'unreadable') {
                    $counts = @($set.Off | Where-Object { -not ($inDomain -eq $false -and $_ -eq 'Domain') })
                    $key = if (-not $counts.Count) { if ($inDomain -eq $false -and $set.Off -contains 'Domain') { 'secFirewallOnNoDomain' } else { 'secFirewallOn' } }
                    elseif ($other -in 'on', 'on 0x11', 'one of two') { 'secFirewallThirdParty' }
                    else { 'secFirewallOff' }
                    $severity = switch ($key) {
                        'secFirewallThirdParty' { 'Info' }
                        'secFirewallOff' { if ($counts -contains 'Public') { 'Critical' } else { 'Warning' } }
                        default { 'OK' }
                    }
                    $domainText = if ($null -eq $inDomain) { 'unknown' } else { $inDomain }
                    It "off=[$($set.Off -join ',')] domain=$domainText other=${other}: $key $severity" {
                        $global:FwCase = @{ Off = $set.Off; InDomain = $inDomain; Other = $other }
                        foreach ($pcProfile in 'work', 'home') {
                            $script:Profile = $pcProfile
                            $results = @(& $scanFirewall)
                            & $verify $results $key $severity
                            if ($key -eq 'secFirewallOff') {
                                $details = Get-ResultText $results[0] 'details'
                                $details | Should Not Match '\{\w+\}|@sec\.'
                                if ($other -eq 'unreadable') { $details | Should Match 'could not be checked' } else { $details | Should Match 'No other active firewall' }
                            }
                        }
                    }
                }
            }
        }
        $cases = @(
            @{ Name = 'Public off by policy'; Off = @('Public'); PolicyOff = @('Public'); Key = 'secFirewallPolicy'; Severity = 'Critical' }
            @{ Name = 'Private off by policy'; Off = @('Private'); PolicyOff = @('Private'); Key = 'secFirewallPolicy'; Severity = 'Warning' }
            @{ Name = 'Domain off by policy, in a domain'; Off = @('Domain'); PolicyOff = @('Domain'); Key = 'secFirewallPolicy'; Severity = 'Warning' }
            @{ Name = 'Private by policy, Public by hand'; Off = @('Private', 'Public'); PolicyOff = @('Private'); Key = 'secFirewallPolicy'; Severity = 'Critical' }
            @{ Name = 'off by policy, another one active'; Off = @('Public'); PolicyOff = @('Public'); Other = 'on'; Key = 'secFirewallThirdParty'; Severity = 'Info' }
            @{ Name = 'service stopped, nobody else'; Service = 'Stopped'; Key = 'secFirewallStopped'; Severity = 'Critical' }
            @{ Name = 'service stopped, the other one expired'; Service = 'Stopped'; Other = 'expired'; Key = 'secFirewallStopped'; Severity = 'Critical' }
            @{ Name = 'service stopped, Security Center unreadable'; Service = 'Stopped'; Other = 'unreadable'; Key = 'secFirewallStopped'; Severity = 'Critical' }
            @{ Name = 'service stopped, PC without a domain'; Service = 'Stopped'; NoDomain = $true; Key = 'secFirewallStopped'; Severity = 'Critical' }
            @{ Name = 'service stopped, another one active'; Service = 'Stopped'; Other = 'on'; Key = 'secFirewallThirdParty'; Severity = 'Info' }
            @{ Name = 'service removed, nobody else'; Service = 'absent'; Key = 'secFirewallStopped'; Severity = 'Critical' }
            @{ Name = 'service state unreadable, profiles say on'; Service = 'unreadable'; Key = 'secFirewallOn'; Severity = 'OK' }
            @{ Name = 'profiles unreadable, service runs'; ReadFails = $true; Key = 'checkFailed'; Severity = 'Unknown' }
            @{ Name = 'no profile reported is not "on"'; NoProfiles = $true; Key = 'checkFailed'; Severity = 'Unknown' }
        )
        foreach ($case in $cases) {
            It "$($case.Name): $($case.Key) $($case.Severity)" {
                $global:FwCase = $case.Clone()
                $global:FwCase.InDomain = -not $case.NoDomain
                foreach ($pcProfile in 'work', 'home') {
                    $script:Profile = $pcProfile
                    $results = @(& $scanFirewall)
                    & $verify $results $case.Key $case.Severity
                    if ($case.Key -eq 'secFirewallStopped') {
                        foreach ($code in 'en', 'uk') {
                            Set-Language -Code $code
                            try {
                                foreach ($field in 'title', 'summary', 'whyLine', 'next', 'details', 'why', 'steps') {
                                    $text = @(Get-ResultText $results[0] $field) -join ' '
                                    $text | Should Not BeNullOrEmpty
                                    $text | Should Not Match '\{[\w:]+\}|@sec\.'
                                    $text | Should Not Match ([regex]::Escape((Get-Text -Key 'fixes.enableFirewall.title')))          # the button could not work
                                }
                            }
                            finally { Set-Language -Code 'en' }
                        }
                    }
                }
            }
        }
        It '"my setting" lasts only as long as the other firewall: gone or expired = a problem again at once' {
            Remove-Item -LiteralPath $script:Paths.Acknowledged -ErrorAction SilentlyContinue
            $global:FwCase = @{ Off = @('Domain', 'Private', 'Public'); InDomain = $false; Other = 'on' }
            Set-Acknowledgement -Result (& $scanFirewall) -On $true
            $accepted = @(Apply-Acknowledgements -Results @(& $scanFirewall))[0]
            $accepted.Acknowledged | Should Be $true
            Get-HealthScore -Results @($accepted) | Should Be 100
            foreach ($gone in 'none', 'expired', 'off', 'unreadable') {
                $global:FwCase.Other = $gone
                $now = @(Apply-Acknowledgements -Results @(& $scanFirewall))[0]
                $now.TextKey | Should Be 'secFirewallOff'
                $now.Severity | Should Be 'Critical'
                [bool]$now.Acknowledged | Should Be $false
            }
        }
    }
    finally {
        $script:Profile = $saved.Profile; $script:LastScan = $saved.Last; $script:Paths.Acknowledged = $saved.Ack
        Remove-Variable -Name FwCase -Scope Global -ErrorAction SilentlyContinue
    }
}
