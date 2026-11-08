<#
    REAL check: Security settings (basic security hygiene, Cyber Essentials style). Read-only.
    Facts: Get-SecurityFacts (Security.Collect.ps1). Every fix offered here needs your decision; none is ever
    in "Fix all safe issues" (category 'security' is on the batch never-list in Batch.ps1).
      sec-0-firewall   effective state of the Domain / Private / Public profiles. All on = OK; some off = Warning,
                       all off = Critical; off by group policy = Warning (no fix: change the policy);
                       off but another firewall is active in Windows Security = Info
      sec-1-uac        UAC off (EnableLUA 0) = Critical; administrators not asked (ConsentPromptBehaviorAdmin 0) = Warning
      sec-2-smb1       SMBv1 server on = Critical; SMBv1 client / feature on = Warning
      sec-3-rdp        Remote Desktop off = OK; on with NLA = Info; on without NLA = Warning
      sec-4-autologon  automatic sign-in with a stored password = Critical; without = Warning;
                       a password left behind with auto sign-in off = Warning
      sec-5-builtin    built-in Administrator or Guest enabled = Warning. Disabling is offered only when it cannot
                       lock anyone out (Get-BuiltinAccountBlock in Fix.Run.ps1); otherwise the card says why not
      sec-6-admins     the user at the screen is an administrator (Cyber Essentials: no admin for daily work)
      sec-7-autorun    AutoRun / AutoPlay not switched off for removable drives and CDs (Cyber Essentials)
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
    AutoLogon = "`$k = Get-Item 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'; `$k.GetValue('AutoAdminLogon'); `$k.GetValueNames() -contains 'DefaultPassword'"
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
    'Atera'                      = 'Atera'
    'NinjaOne'                   = 'NinjaRMM|NinjaOne'
    'Remote Utilities'           = 'Remote Utilities'
}

# Cards that only matter for Cyber Essentials: Info on a Home PC.
$script:SecurityCeOnlyIds = @('sec-6-admins', 'sec-7-autorun', 'sec-8-lock', 'sec-9-remote')

# NoDriveTypeAutoRun bits that must be set: 0x04 removable drives (USB sticks), 0x20 CD / DVD.
$script:AutoRunRequiredBits = 0x24

function Get-RemoteAccessTools {
    param([string[]]$Names)
    @(foreach ($tool in $script:RemoteToolPatterns.Keys) {
            if (@($Names | Where-Object { $_ -match $script:RemoteToolPatterns[$tool] }).Count) { $tool }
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
        $profiles = @($Facts.Firewall.Profiles)
        $off = @($profiles | Where-Object { -not $_.Enabled })
        $other = @($Facts.Firewall.ThirdParty | Where-Object { $_.Active } | ForEach-Object { $_.Name })
        $fwList = { param($List) if ($List.Count) { New-JoinedTextArg -Keys @($List | ForEach-Object { "sec.fwProfile.$($_.Name)" }) } else { '@sec.none' } }
        $fwArgs = @{
            on     = & $fwList @($profiles | Where-Object { $_.Enabled })
            off    = & $fwList $off
            other  = $(if ($other.Count) { $other -join ', ' } else { '@sec.none' })
            policy = [bool]@($off | Where-Object { $_.PolicyOff }).Count
        }
        if (-not $off.Count) { & $new 'sec-0-firewall' 'OK' 'secFirewallOn' $cmd.Firewall $fwArgs }
        elseif ($other.Count) { & $new 'sec-0-firewall' 'Info' 'secFirewallThirdParty' $cmd.Firewall $fwArgs }
        elseif ($fwArgs.policy) { & $new 'sec-0-firewall' 'Warning' 'secFirewallPolicy' $cmd.Firewall $fwArgs }
        else { & $new 'sec-0-firewall' $(if ($off.Count -ge $profiles.Count) { 'Critical' } else { 'Warning' }) 'secFirewallOff' $cmd.Firewall $fwArgs }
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
        $server = $smb.ServerConfig -eq $true -or $smb.Server -eq 1
        $client = $smb.Client -eq 1 -or $smb.Feature -eq 1
        if ($server) { & $new 'sec-2-smb1' 'Critical' 'secSmb1Server' $cmd.Smb1 }
        elseif ($client) { & $new 'sec-2-smb1' 'Warning' 'secSmb1Client' $cmd.Smb1 }
        elseif ($null -eq $smb.Feature -and $null -eq $smb.Client -and $null -eq $smb.Server -and $null -eq $smb.ServerConfig) {
            & $failed 'smb1' 'sec-2' '@sec.smb1Unknown'
        }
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
        $auto = $Facts.AutoLogon
        if ($auto.Enabled -and $auto.PasswordStored) { & $new 'sec-4-autologon' 'Critical' 'secAutoLogonPassword' $cmd.AutoLogon }
        elseif ($auto.Enabled) { & $new 'sec-4-autologon' 'Warning' 'secAutoLogon' $cmd.AutoLogon }
        elseif ($auto.PasswordStored) { & $new 'sec-4-autologon' 'Warning' 'secAutoLogonLeftover' $cmd.AutoLogon }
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
        else { & $new 'sec-7-autorun' 'Warning' 'secAutoRunOn' $cmd.AutoRun }
    }

    # 8. lock after inactivity
    if ($Facts.Errors['lock']) { & $failed 'lock' 'sec-8' }
    else {
        $lock = Get-LockSeconds -Lock $Facts.Lock
        $limit = [double]$script:SecurityLimits.LockMaxMinutes
        if (-not $lock) { & $new 'sec-8-lock' 'Warning' 'secLockNone' $cmd.Lock @{ limit = $limit } }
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
