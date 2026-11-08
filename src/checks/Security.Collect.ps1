<#
    Data collection for the "Security settings" check. Read-only, BACKGROUND worker.
    Uses src\engine: the local account facts (Get-LocalAccountFacts) are the same
    ones "Disable built-in Administrator / Guest" checks again right before it changes anything.

    Per-user settings (AutoPlay, screen saver, programs installed for one user) are read for the user signed
    in at the screen (Get-SignedInUser in src\engine), not for the administrator PC Scanner may run as.

    PRIVACY: what leaves this file are numbers, yes / no flags and the names of installed programs and
    firewall products. Never account names, SIDs, passwords or the auto sign-in password (only whether
    one is stored: the registry value names are listed, the value itself is never read).
#>

$SecurityFirewallPolicyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsFirewall'
$SecurityRdpPolicyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'

# One registry value, or $null when the key or the value does not exist.
function Get-SecurityRegValue {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)
    try { (Get-Item -Path $Path -ErrorAction Stop).GetValue($Name) } catch { $null }
}

function ConvertTo-NullableInt {
    param($Value)
    $number = 0
    if ($null -ne $Value -and [int]::TryParse([string]$Value, [ref]$number)) { return $number }
    $null
}

# Effective state of each firewall profile (ActiveStore = local settings + group policy) and whether a
# policy switches it off; other firewalls registered in Windows Security (their product names only).
function Get-FirewallFacts {
    $profiles = @(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop | ForEach-Object {
            $policyName = if ([string]$_.Name -eq 'Private') { 'PrivateProfile' } else { '{0}Profile' -f $_.Name }
            [pscustomobject]@{
                Name      = [string]$_.Name
                Enabled   = [string]$_.Enabled -eq 'True'
                PolicyOff = (ConvertTo-NullableInt (Get-SecurityRegValue -Path "$SecurityFirewallPolicyKey\$policyName" -Name 'EnableFirewall')) -eq 0
            }
        })
    $thirdParty = @()
    try {
        # productState: bits 12-15 = 1 when the product is switched on
        $thirdParty = @(Get-CimInstance -Namespace 'root\SecurityCenter2' -ClassName FirewallProduct -ErrorAction Stop |
                ForEach-Object { [pscustomobject]@{ Name = [string]$_.displayName; Active = (([int]$_.productState -shr 12) -band 0xF) -eq 1 } })
    }
    catch { }        # Windows Server has no Security Center: no third-party firewall is reported there
    [pscustomobject]@{ Profiles = $profiles; ThirdParty = $thirdParty }
}

function Get-UacFacts {
    $key = Get-Item -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction Stop
    [pscustomobject]@{
        EnableLUA                  = ConvertTo-NullableInt $key.GetValue('EnableLUA')
        ConsentPromptBehaviorAdmin = ConvertTo-NullableInt $key.GetValue('ConsentPromptBehaviorAdmin')
        PromptOnSecureDesktop      = ConvertTo-NullableInt $key.GetValue('PromptOnSecureDesktop')
    }
}

# Win32_OptionalFeature InstallState: 1 enabled, 2 disabled, 3 absent (works without Administrator).
function Get-Smb1Facts {
    $states = @{}
    foreach ($feature in @(Get-CimInstance -ClassName Win32_OptionalFeature -Filter "Name='SMB1Protocol' OR Name='SMB1Protocol-Client' OR Name='SMB1Protocol-Server'" -ErrorAction Stop)) {
        $states[[string]$feature.Name] = [int]$feature.InstallState
    }
    $serverConfig = try { [bool](Get-SmbServerConfiguration -ErrorAction Stop).EnableSMB1Protocol } catch { $null }
    [pscustomobject]@{ Feature = $states['SMB1Protocol']; Client = $states['SMB1Protocol-Client']; Server = $states['SMB1Protocol-Server']; ServerConfig = $serverConfig }
}

# Group policy values win over the local ones.
function Get-RdpFacts {
    $deny = Get-SecurityRegValue -Path $SecurityRdpPolicyKey -Name 'fDenyTSConnections'
    if ($null -eq $deny) { $deny = Get-SecurityRegValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name 'fDenyTSConnections' }
    $nla = Get-SecurityRegValue -Path $SecurityRdpPolicyKey -Name 'UserAuthentication'
    $nlaPolicy = $null -ne $nla
    if (-not $nlaPolicy) { $nla = Get-SecurityRegValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name 'UserAuthentication' }
    [pscustomobject]@{
        Enabled   = (ConvertTo-NullableInt $deny) -eq 0
        Nla       = (ConvertTo-NullableInt $nla) -ne 0          # missing value = Windows default (on)
        NlaPolicy = $nlaPolicy
    }
}

# AutoAdminLogon is read; for the password only the value NAMES are listed - DefaultPassword is never read.
function Get-AutoLogonFacts {
    $key = Get-Item -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -ErrorAction Stop
    [pscustomobject]@{
        Enabled        = [string]$key.GetValue('AutoAdminLogon') -eq '1'
        PasswordStored = @($key.GetValueNames()) -contains 'DefaultPassword'
    }
}

# Same facts as the fix uses, without the SIDs (they never leave the background worker). Blocks: why a
# built-in account must not be disabled ($null = safe), from the same Get-BuiltinAccountBlock the fix asks again.
function Get-AccountFactsForScan {
    $facts = Get-LocalAccountFacts
    $blocks = @{ Administrator = Get-BuiltinAccountBlock -Kind Administrator -Facts $facts; Guest = Get-BuiltinAccountBlock -Kind Guest -Facts $facts }
    $facts.Accounts = @($facts.Accounts | ForEach-Object { [pscustomobject]@{ Rid = $_.Rid; Enabled = $_.Enabled; IsAdmin = $_.IsAdmin; IsCurrent = $_.IsCurrent } })
    $facts | Add-Member -NotePropertyName Blocks -NotePropertyValue $blocks -PassThru
}

# NoDriveTypeAutoRun: machine policy (HKLM) wins over the user's; DisableAutoplay = Settings > AutoPlay off.
function Get-AutoRunFacts {
    param([Parameter(Mandatory)]$User)
    $explorer = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'
    [pscustomobject]@{
        Machine         = ConvertTo-NullableInt (Get-SecurityRegValue -Path "HKLM:\$explorer" -Name 'NoDriveTypeAutoRun')
        User            = ConvertTo-NullableInt (Get-UserRegValue -User $User -SubKey $explorer -Name 'NoDriveTypeAutoRun')
        DisableAutoplay = (ConvertTo-NullableInt (Get-UserRegValue -User $User -SubKey 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\AutoplayHandlers' -Name 'DisableAutoplay')) -eq 1
    }
}

# Lock after inactivity: the machine inactivity limit (security policy) or a password-protected screen
# saver (group policy first, then the user's own setting). The screen saver file is only checked for presence.
function Get-LockFacts {
    param([Parameter(Mandatory)]$User)
    $saver = {
        param($Path)
        $active = Get-SecurityRegValue -Path $Path -Name 'ScreenSaveActive'
        if ($null -eq $active) { return $null }
        [pscustomobject]@{
            Active     = [string]$active -eq '1'
            Secure     = [string](Get-SecurityRegValue -Path $Path -Name 'ScreenSaverIsSecure') -eq '1'
            TimeoutSec = ConvertTo-NullableInt (Get-SecurityRegValue -Path $Path -Name 'ScreenSaveTimeOut')
            HasSaver   = [bool](Get-SecurityRegValue -Path $Path -Name 'SCRNSAVE.EXE')
        }
    }
    $policy = & $saver "$($User.Hive)\Software\Policies\Microsoft\Windows\Control Panel\Desktop"
    [pscustomobject]@{
        InactivitySec = ConvertTo-NullableInt (Get-SecurityRegValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name 'InactivityTimeoutSecs')
        Saver         = $(if ($policy) { $policy } else { & $saver "$($User.Hive)\Control Panel\Desktop" })
        SaverPolicy   = [bool]$policy
        # sleep after N seconds + "require sign-in on wake-up" also locks the PC (plugged-in values: the longer case)
        SleepSec      = Get-PowerSettingAc -Subgroup 'SUB_SLEEP' -Setting 'STANDBYIDLE' -Guid '29f6c1db-86da-48c5-9fdb-f2b67b1f44da'
        WakeLock      = Get-PowerSettingAc -Subgroup 'SUB_NONE' -Setting 'CONSOLELOCK' -Guid '0e796bdb-100d-47d6-a2d5-f7d2daa51f51' -Hidden
    }
}

# Plugged-in (AC) value of a power setting of the active power plan; a power policy (Group Policy) wins.
# powercfg's labels are translated, so only its numbers are used: the last two are the AC and DC values.
function Get-PowerSettingAc {
    param([Parameter(Mandatory)][string]$Subgroup, [Parameter(Mandatory)][string]$Setting, [Parameter(Mandatory)][string]$Guid, [switch]$Hidden)
    $policy = ConvertTo-NullableInt (Get-SecurityRegValue -Path "HKLM:\SOFTWARE\Policies\Microsoft\Power\PowerSettings\$Guid" -Name 'ACSettingIndex')
    if ($null -ne $policy) { return $policy }
    $query = if ($Hidden) { '/qh' } else { '/q' }
    $values = @(foreach ($line in @(& (Join-Path ([Environment]::SystemDirectory) 'powercfg.exe') $query SCHEME_CURRENT $Subgroup $Setting 2>$null)) {
            if ([string]$line -match ':\s*0x([0-9a-fA-F]{8})\s*$') { [Convert]::ToInt32($Matches[1], 16) }
        })
    if ($values.Count -ge 2) { return $values[$values.Count - 2] }
    $null
}

# Names of installed programs and services; Security.ps1 picks the remote-access tools from them.
function Get-InstalledNames {
    param([Parameter(Mandatory)]$User)
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($path in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', "$($User.Hive)\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*") {
        foreach ($item in @(Get-ItemProperty -Path $path -Name DisplayName -ErrorAction SilentlyContinue)) { if ($item.DisplayName) { $names.Add([string]$item.DisplayName) } }
    }
    foreach ($service in @(Get-Service -ErrorAction SilentlyContinue)) { $names.Add([string]$service.Name); $names.Add([string]$service.DisplayName) }
    @($names | Where-Object { $_ } | Select-Object -Unique)
}

function Get-SecurityFacts {
    $user = Get-SignedInUser
    $facts = [pscustomobject]@{
        Firewall = $null; Uac = $null; Smb1 = $null; Rdp = $null; AutoLogon = $null; Accounts = $null
        AutoRun = $null; Lock = $null; Installed = @(); Errors = @{}
    }
    $parts = [ordered]@{
        firewall = { $facts.Firewall = Get-FirewallFacts }
        uac      = { $facts.Uac = Get-UacFacts }
        smb1     = { $facts.Smb1 = Get-Smb1Facts }
        rdp      = { $facts.Rdp = Get-RdpFacts }
        autologon = { $facts.AutoLogon = Get-AutoLogonFacts }
        accounts = { $facts.Accounts = Get-AccountFactsForScan }
        autorun  = { $facts.AutoRun = Get-AutoRunFacts -User $user }
        lock     = { $facts.Lock = Get-LockFacts -User $user }
        remote   = { $facts.Installed = @(Get-InstalledNames -User $user) }
    }
    foreach ($name in $parts.Keys) {
        try { & $parts[$name] } catch { $facts.Errors[$name] = Hide-UserSid $_.Exception.Message }
    }
    $facts
}
