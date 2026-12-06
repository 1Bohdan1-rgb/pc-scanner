<#
    REAL check: Security settings (basic security hygiene, Cyber Essentials style). Read-only.
    Facts: Get-SecurityFacts (Security.Collect.ps1). Every fix offered here needs your decision; none is ever
    in "Fix all safe issues" (category 'security' is on the batch never-list in Batch.ps1).
      sec-0-firewall   effective state of the Domain / Private / Public profiles. All on = OK. Off while ANOTHER
                       firewall is active in Windows Security (on - not off, snoozed or expired) = Info, can be "my
                       setting". Off without one is never "my setting" and is rated by the network category of the
                       profile, used right now or not: Public (untrusted) off = Critical, only Private / Domain
                       (trusted) off = Warning. The same when a group policy switches it off (no fix: change the
                       policy). Its service stopped or removed = every profile off = Critical (no fix: the button
                       could not work). On a PC that is not in a domain the Domain profile is never used: it does
                       not count (only it off = OK)
      sec-1-uac        UAC off (EnableLUA 0) = Critical; administrators not asked (ConsentPromptBehaviorAdmin 0) = Warning
      sec-2-smb1       SMBv1 server really on (server component enabled AND the server not set to refuse SMB1)
                       = Critical; SMBv1 client on = Warning; installed but switched off = Info; off / absent = OK.
                       EnableSMB1Protocol alone is only a setting: without the server component nothing listens
      sec-3-rdp        Remote Desktop off = OK; on with NLA = Info; on without NLA = Warning
      sec-4-autologon  automatic sign-in (AutoAdminLogon 1) with a NON-EMPTY stored password = Critical (may be
                       accepted as "my setting", with the extra warning: kiosks use it on purpose); without = Warning;
                       a non-empty password left behind with auto sign-in off = Warning. An empty DefaultPassword
                       value is nothing. AutoAdminLogon 1 without a stored password while that account signs in with
                       Windows Hello (PIN / biometrics) = Info, not a Warning: Hello is a secure sign-in, the flag alone
                       is not an automatic sign-in (a password kept by netplwiz in LSA cannot be seen, so not OK)
      sec-5-builtin    built-in Administrator or Guest enabled = Warning. Disabling is offered only when it cannot
                       lock anyone out (Get-BuiltinAccountBlock in Fix.Run.ps1); otherwise the card says why not
      sec-6-admins     the user at the screen is an administrator (Cyber Essentials: no admin for daily work)
      sec-7-autorun    AutoRun / AutoPlay not switched off for removable drives and CDs (Cyber Essentials): Info -
                       the Windows default on almost every PC, not a warning on its own
      sec-8-lock       no lock after <= security.screenLockMaxMinutes of inactivity (Cyber Essentials)
      sec-9-remote     remote-access programs installed (AnyDesk, TeamViewer, ...) (Cyber Essentials)
    Profile "home": the Cyber Essentials-only cards (6-9) are Info instead of Warning; the rest is the same.
    PRIVACY: counts and flags only - no account names, SIDs, passwords or licence keys.
#>

$script:SecurityLimits = @{
    LockMaxMinutes = Get-Threshold 'security.screenLockMaxMinutes'
}

$script:SecurityCommands = @{
    Firewall  = 'Get-NetFirewallProfile -PolicyStore ActiveStore | Select-Object Name, Enabled; Get-CimInstance -Namespace root\SecurityCenter2 -ClassName FirewallProduct | Select-Object displayName, productState'
    Uac       = "Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' | Select-Object EnableLUA, ConsentPromptBehaviorAdmin, PromptOnSecureDesktop"
    Smb1      = "Get-CimInstance Win32_OptionalFeature -Filter ""Name LIKE 'SMB1Protocol%'"" | Select-Object Name, InstallState; Get-SmbServerConfiguration | Select-Object EnableSMB1Protocol"
    Rdp       = "Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections; Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name UserAuthentication"
    AutoLogon = "`$k = Get-Item 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'; `$k.GetValue('AutoAdminLogon'); (`$k.GetValueNames() -contains 'DefaultPassword') -and ([string]`$k.GetValue('DefaultPassword')).Length -gt 0"
    Builtin   = "Get-LocalUser | Where-Object { `$_.SID -match '-50[01]$' } | Select-Object Enabled, @{ n = 'RID'; e = { `$_.SID.Value.Split('-')[-1] } }"
    Accounts  = "Get-LocalUser | Select-Object Enabled, @{ n = 'RID'; e = { `$_.SID.Value.Split('-')[-1] } }"
    Admins    = 'Get-LocalGroupMember -SID S-1-5-32-544 | Select-Object ObjectClass, PrincipalSource'
    AutoRun   = "Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer' -Name NoDriveTypeAutoRun"
    Lock      = "Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name InactivityTimeoutSecs; Get-ItemProperty 'HKCU:\Control Panel\Desktop' | Select-Object ScreenSaveActive, ScreenSaverIsSecure, ScreenSaveTimeOut"
    Remote    = 'Get-ItemProperty HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*, HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\* | Select-Object DisplayName; Get-Service | Select-Object Name, DisplayName'
}

# Remote-access programs: name shown -> pattern for program / service names. Legitimate IT tools are listed
# too: the card only asks whether IT knows about them (scammers install the same tools).
$script:RemoteToolPatterns = [ordered]@{
    'AnyDesk'                    = 'AnyDesk'
    'TeamViewer'                 = 'TeamViewer'
    'ConnectWise ScreenConnect'  = 'ScreenConnect|ConnectWise Control'
    'Splashtop'                  = 'Splashtop'
    'LogMeIn'                    = 'LogMeIn'
    'RustDesk'                   = 'RustDesk'
    'VNC'                        = 'RealVNC|TightVNC|UltraVNC|TigerVNC|VNC Server'
    'Chrome Remote Desktop'      = 'Chrome Remote Desktop'
    'Supremo'                    = '^Supremo'
    'UltraViewer'                = 'UltraViewer'
    'AeroAdmin'                  = 'AeroAdmin'
    'Ammyy Admin'                = 'Ammyy'
    'RemotePC'                   = '^RemotePC'
    'Zoho Assist'                = 'Zoho Assist'
    'GoTo Resolve / GoToAssist'  = 'GoTo Resolve|GoToAssist'
    'BeyondTrust Remote Support' = 'BeyondTrust|Bomgar'
    'DWService'                  = 'DWAgent|DWService'
    'Atera'                      = '^Atera ?Agent\b'
    'NinjaOne'                   = 'NinjaRMM|NinjaOne'
    'Remote Utilities'           = 'Remote Utilities'
}

# Cards that only matter for Cyber Essentials: Info on a Home PC.
$script:SecurityCeOnlyIds = @('sec-6-admins', 'sec-7-autorun', 'sec-8-lock', 'sec-9-remote')

# NoDriveTypeAutoRun bits that must be set: 0x04 removable drives (USB sticks), 0x20 CD / DVD.
$script:AutoRunRequiredBits = 0x24

# A name matches only where a word starts: "Atera" is a tool, the letters in "bilateral" are not.
function Get-RemoteAccessTools {
    param([string[]]$Names)
    @(foreach ($tool in $script:RemoteToolPatterns.Keys) {
            $pattern = '(?<![A-Za-z0-9])(?:{0})' -f $script:RemoteToolPatterns[$tool]
            if (@($Names | Where-Object { $_ -match $pattern }).Count) { $tool }
        })
}

# Lock after inactivity in seconds: the shortest one that really locks, or $null when nothing does.
function Get-LockSeconds {
    param($Lock)
    $candidates = @()
    if ([int]$Lock.InactivitySec -gt 0) { $candidates += [pscustomobject]@{ Seconds = [int]$Lock.InactivitySec; Source = 'inactivity' } }
    $saver = $Lock.Saver
    if ($saver -and $saver.Active -and $saver.Secure -and $saver.HasSaver -and [int]$saver.TimeoutSec -gt 0) {
        $candidates += [pscustomobject]@{ Seconds = [int]$saver.TimeoutSec; Source = $(if ($Lock.SaverPolicy) { 'saverPolicy' } else { 'saver' }) }
    }
    if ([int]$Lock.SleepSec -gt 0 -and $Lock.WakeLock -eq 1) { $candidates += [pscustomobject]@{ Seconds = [int]$Lock.SleepSec; Source = 'sleep' } }
    @($candidates | Sort-Object Seconds)[0]
}

function ConvertTo-SecurityResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:SecurityCommands
    $homeProfile = $script:Profile -eq 'home'
    $new = {
        param($Id, $Severity, $Key, $Command, $TextArgs = @{})
        if ($homeProfile -and $script:SecurityCeOnlyIds -contains $Id -and $Severity -in 'Warning', 'Critical') { $Severity = 'Info' }
        New-ScanResult -Id $Id -CheckId 'security' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs
    }
    $failed = {
        param($Part, $Id, $Message = $Facts.Errors[$Part])
        New-CheckFailedResult -CheckId 'security' -Id "$Id-error" -PartKey "sec.part.$Part" -Message $Message -Command $cmd[$Part]
    }

    # 0. Windows Firewall
    if ($Facts.Errors['firewall']) { & $failed 'firewall' 'sec-0' }
    else {
        $all = @($Facts.Firewall.Profiles)
        # not in a domain: the Domain profile is never used, so it being off changes nothing ($null = not known: counted)
        $noDomain = $Facts.Firewall.PSObject.Properties['PartOfDomain'] -and $Facts.Firewall.PartOfDomain -eq $false
        $profiles = @($all | Where-Object { -not ($noDomain -and $_.Name -eq 'Domain') })
        $domainOffUnused = $noDomain -and @($all | Where-Object { $_.Name -eq 'Domain' -and -not $_.Enabled }).Count
        $off = @($profiles | Where-Object { -not $_.Enabled })
        $other = @($Facts.Firewall.ThirdParty | Where-Object { $_.Active } | ForEach-Object { $_.Name })
        $stopped = $Facts.Firewall.PSObject.Properties['ServiceStopped'] -and $Facts.Firewall.ServiceStopped
        $othersUnknown = $Facts.Firewall.PSObject.Properties['ThirdPartyError'] -and $Facts.Firewall.ThirdPartyError
        $fwLevel = if (@($off | Where-Object { $_.Name -eq 'Public' }).Count) { 'Critical' } else { 'Warning' }          # Public = untrusted
        $fwList = { param($List) if ($List.Count) { New-JoinedTextArg -Keys @($List | ForEach-Object { "sec.fwProfile.$($_.Name)" }) } else { '@sec.none' } }
        $fwArgs = @{
            on     = & $fwList @($profiles | Where-Object { $_.Enabled })
            off    = & $fwList $off
            other  = $(if ($other.Count) { $other -join ', ' } else { '@sec.none' })
            others = $(if ($othersUnknown) { '@sec.fw.otherUnknown' } else { '@sec.fw.noOther' })
            policy = [bool]@($off | Where-Object { $_.PolicyOff }).Count
        }
        if (-not $off.Count) { & $new 'sec-0-firewall' 'OK' $(if ($domainOffUnused) { 'secFirewallOnNoDomain' } else { 'secFirewallOn' }) $cmd.Firewall $fwArgs }
        elseif ($other.Count) { & $new 'sec-0-firewall' 'Info' 'secFirewallThirdParty' $cmd.Firewall $fwArgs }
        elseif ($stopped) { & $new 'sec-0-firewall' $fwLevel 'secFirewallStopped' $cmd.Firewall $fwArgs }
        elseif ($fwArgs.policy) { & $new 'sec-0-firewall' $fwLevel 'secFirewallPolicy' $cmd.Firewall $fwArgs }
        else { & $new 'sec-0-firewall' $fwLevel 'secFirewallOff' $cmd.Firewall $fwArgs }
    }

    # 1. UAC
    if ($Facts.Errors['uac']) { & $failed 'uac' 'sec-1' }
    else {
        $uac = $Facts.Uac
        $consent = if ($null -ne $uac.ConsentPromptBehaviorAdmin) { [int]$uac.ConsentPromptBehaviorAdmin } else { 5 }   # missing = Windows default
        $uacArgs = @{ level = "@sec.uacLevel.$('c' + $consent)" }
        if ($uac.EnableLUA -eq 0) { & $new 'sec-1-uac' 'Critical' 'secUacOff' $cmd.Uac $uacArgs }
        elseif ($consent -eq 0) { & $new 'sec-1-uac' 'Warning' 'secUacNoPrompt' $cmd.Uac $uacArgs }
        else { & $new 'sec-1-uac' 'OK' 'secUacOn' $cmd.Uac $uacArgs }
    }

    # 2. SMBv1
    if ($Facts.Errors['smb1']) { & $failed 'smb1' 'sec-2' }
    else {
        $smb = $Facts.Smb1
        # is the server component there? (older Windows has only the SMB1Protocol feature; $null = list not readable)
        $serverInstalled = if ($null -ne $smb.Server) { $smb.Server -eq 1 } elseif ($null -ne $smb.Feature) { $smb.Feature -eq 1 } else { $null }
        # really on = the component is there and the server is not set to refuse SMB1. Without a readable feature
        # list (e.g. Windows Server) the server's own setting decides.
        $server = if ($null -eq $serverInstalled) { $smb.ServerConfig -eq $true } else { $serverInstalled -and $smb.ServerConfig -ne $false }
        $client = $smb.Client -eq 1 -or ($null -eq $smb.Client -and $smb.Feature -eq 1)
        $installed = @($smb.Feature, $smb.Client, $smb.Server) -contains 1
        if ($server) { & $new 'sec-2-smb1' 'Critical' 'secSmb1Server' $cmd.Smb1 }
        elseif ($client) { & $new 'sec-2-smb1' 'Warning' 'secSmb1Client' $cmd.Smb1 }
        elseif ($null -eq $smb.Feature -and $null -eq $smb.Client -and $null -eq $smb.Server -and $null -eq $smb.ServerConfig) {
            & $failed 'smb1' 'sec-2' '@sec.smb1Unknown'
        }
        elseif ($installed) { & $new 'sec-2-smb1' 'Info' 'secSmb1Disabled' $cmd.Smb1 }
        else { & $new 'sec-2-smb1' 'OK' 'secSmb1Off' $cmd.Smb1 }
    }

    # 3. Remote Desktop
    if ($Facts.Errors['rdp']) { & $failed 'rdp' 'sec-3' }
    elseif (-not $Facts.Rdp.Enabled) { & $new 'sec-3-rdp' 'OK' 'secRdpOff' $cmd.Rdp }
    elseif ($Facts.Rdp.Nla) { & $new 'sec-3-rdp' 'Info' 'secRdpOn' $cmd.Rdp }
    else { & $new 'sec-3-rdp' 'Warning' 'secRdpNoNla' $cmd.Rdp @{ policy = [bool]$Facts.Rdp.NlaPolicy } }

    # 4. automatic sign-in
    if ($Facts.Errors['autologon']) { & $failed 'autologon' 'sec-4' }
    else {
        $auto = $Facts.AutoLogon      # PasswordStored: a NON-EMPTY DefaultPassword ($null = size not readable: not assumed)
        if ($auto.Enabled -and $auto.PasswordStored -eq $true) { & $new 'sec-4-autologon' 'Critical' 'secAutoLogonPassword' $cmd.AutoLogon }
        # the flag, no password in the registry, and the account signs in with Windows Hello: a secure sign-in
        elseif ($auto.Enabled -and $auto.PasswordStored -eq $false -and $auto.PSObject.Properties['Hello'] -and $auto.Hello -eq $true) {
            & $new 'sec-4-autologon' 'Info' 'secAutoLogonHello' $cmd.AutoLogon
        }
        elseif ($auto.Enabled) { & $new 'sec-4-autologon' 'Warning' 'secAutoLogon' $cmd.AutoLogon }
        elseif ($auto.PasswordStored -eq $true) { & $new 'sec-4-autologon' 'Warning' 'secAutoLogonLeftover' $cmd.AutoLogon }
        else { & $new 'sec-4-autologon' 'OK' 'secAutoLogonOff' $cmd.AutoLogon }
    }

    # 5-6. accounts
    $accounts = $Facts.Accounts
    $accountsError = if ($Facts.Errors['accounts']) { $Facts.Errors['accounts'] } elseif ($accounts -and $accounts.Error) { $accounts.Error } else { $null }
    if ($accountsError) { & $failed 'accounts' 'sec-5' $accountsError }
    else {
        $admin = [bool]@($accounts.Accounts | Where-Object { [long]$_.Rid -eq 500 -and $_.Enabled }).Count
        $guest = [bool]@($accounts.Accounts | Where-Object { [long]$_.Rid -eq 501 -and $_.Enabled }).Count
        if (-not $admin -and -not $guest) { & $new 'sec-5-builtin' 'OK' 'secBuiltinOff' $cmd.Builtin }
        else {
            $adminBlock = if ($admin) { [string]$accounts.Blocks.Administrator } else { '' }
            $guestBlock = if ($guest) { [string]$accounts.Blocks.Guest } else { '' }
            # why a fix is NOT offered (lockout risk, signed in with it, not readable) - in the current language
            $notes = @(foreach ($pair in @(@('admin', $admin, $adminBlock), @('guest', $guest, $guestBlock))) {
                    if ($pair[1] -and $pair[2]) { 'sec.block.{0}.{1}' -f $pair[0], $pair[2] }
                })
            $builtinArgs = @{
                which      = $(if ($admin -and $guest) { '@sec.builtin.both' } elseif ($admin) { '@sec.builtin.admin' } else { '@sec.builtin.guest' })
                admin      = $admin
                guest      = $guest
                adminBlock = $adminBlock
                guestBlock = $guestBlock
                blocked    = New-JoinedTextArg -Keys $notes -Separator ' '
            }
            & $new 'sec-5-builtin' 'Warning' 'secBuiltinOn' $cmd.Builtin $builtinArgs
        }

        if ($accounts.MembersError) { & $failed 'admins' 'sec-6' $accounts.MembersError }
        else {
            $adminArgs = @{
                count     = @($accounts.Accounts | Where-Object { $_.Enabled -and $_.IsAdmin }).Count
                directory = [int]$accounts.DirectoryCount
            }
            if ($accounts.ConsoleAdmin -eq $true) { & $new 'sec-6-admins' 'Warning' 'secAdminDaily' $cmd.Admins $adminArgs }
            elseif ($accounts.ConsoleAdmin -eq $false) { & $new 'sec-6-admins' 'OK' 'secAdminStandard' $cmd.Admins $adminArgs }
            else { & $new 'sec-6-admins' 'Info' 'secAdminNoConsole' $cmd.Admins $adminArgs }
        }
    }

    # 7. AutoRun / AutoPlay
    if ($Facts.Errors['autorun']) { & $failed 'autorun' 'sec-7' }
    else {
        $autoRun = $Facts.AutoRun
        $value = if ($null -ne $autoRun.Machine) { [int]$autoRun.Machine } elseif ($null -ne $autoRun.User) { [int]$autoRun.User } else { $null }
        $policyOff = $null -ne $value -and ($value -band $script:AutoRunRequiredBits) -eq $script:AutoRunRequiredBits
        if ($policyOff) { & $new 'sec-7-autorun' 'OK' 'secAutoRunOff' $cmd.AutoRun @{ source = '@sec.autoRunSource.policy' } }
        elseif ($autoRun.DisableAutoplay) { & $new 'sec-7-autorun' 'OK' 'secAutoRunOff' $cmd.AutoRun @{ source = '@sec.autoRunSource.user' } }
        # the Windows default on almost every PC: for information, not a warning on its own
        else { & $new 'sec-7-autorun' 'Info' 'secAutoRunOn' $cmd.AutoRun }
    }

    # 8. lock after inactivity
    if ($Facts.Errors['lock']) { & $failed 'lock' 'sec-8' }
    else {
        $lock = Get-LockSeconds -Lock $Facts.Lock
        $limit = [double]$script:SecurityLimits.LockMaxMinutes
        # no lock found, but the sleep setting (or its "lock on wake") could not be read: not checked, not "no lock"
        $sleepUnread = $null -eq $Facts.Lock.SleepSec -or ([int]$Facts.Lock.SleepSec -gt 0 -and $null -eq $Facts.Lock.WakeLock)
        if (-not $lock -and $sleepUnread) { New-CheckFailedResult -CheckId 'security' -Id 'sec-8-error' -PartKey 'sec.part.lock' -Message '@sec.unreadable.lock' -Command $cmd.Lock }
        elseif (-not $lock) { & $new 'sec-8-lock' 'Warning' 'secLockNone' $cmd.Lock @{ limit = $limit } }
        else {
            $lockArgs = @{ minutes = [double][math]::Round($lock.Seconds / 60, 1); limit = $limit; source = "@sec.lockSource.$($lock.Source)" }
            if ($lock.Seconds -le $limit * 60) { & $new 'sec-8-lock' 'OK' 'secLockOn' $cmd.Lock $lockArgs }
            else { & $new 'sec-8-lock' 'Warning' 'secLockLong' $cmd.Lock $lockArgs }
        }
    }

    # 9. remote-access programs
    if ($Facts.Errors['remote']) { & $failed 'remote' 'sec-9' }
    else {
        $tools = @(Get-RemoteAccessTools -Names @($Facts.Installed))
        if ($tools.Count) { & $new 'sec-9-remote' 'Warning' 'secRemoteTools' $cmd.Remote @{ list = $tools -join ', '; count = $tools.Count } }
        else { & $new 'sec-9-remote' 'OK' 'secRemoteNone' $cmd.Remote }
    }
}

# Quick tools show a security fix only when a card of the last scan offers it (they all change security
# settings, so they are never shown "just in case"). Same rules as on the cards (Get-OfferedFixes).
function Test-SecurityFixOffered {
    param([Parameter(Mandatory)][string]$FixId, [object[]]$Results = $(if ($script:LastScan) { @($script:LastScan.Results) }))
    Test-FixOfferedInLastScan -FixId $FixId -Results $Results
}
