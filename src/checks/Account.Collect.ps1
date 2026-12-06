<#
    Data collection for the "Account and profile" check. Read-only, BACKGROUND worker.
    Uses src\engine (Get-SignedInUser, Hide-UserSid): everything is read for the user
    signed in at the screen, not for the administrator PC Scanner may be elevated as.

    PRIVACY: what leaves this file are counts, yes / no flags, whole days and sizes. Never the SID or user
    name, profile paths or the password expiry DATE (days only).
#>

$ProfileListKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
$ProfileEventProvider = 'Microsoft-Windows-User Profiles Service'

# ---------- temporary profile ----------

# Signs (Microsoft: "You've been signed in with a temporary profile"):
#   IsTemp      the signed-in user's profile is temporary (Win32_UserProfile.Status bit 1), or Windows only has
#               a "<SID>.bak" key in ProfileList for them (their real profile entry was renamed)
#   BakForUser  a "<SID>.bak" key exists for the signed-in user (the next sign-in may be temporary again)
#   BakOther    number of other accounts with a ".bak" key
#   Events      User Profile Service events 1511 / 1515 (signed in with a temporary profile) in the last -Days
function Get-TempProfileFacts {
    param([Parameter(Mandatory)]$User, [int]$Days = 30)
    $sid = [string]$User.Sid
    if ($sid -notmatch '^S-1-[\d-]+$') { throw 'The signed-in user could not be identified.' }
    $keys = @(Get-ChildItem -LiteralPath $ProfileListKey -ErrorAction Stop | ForEach-Object { [string]$_.PSChildName })
    $userProfile = @(Get-CimInstance -ClassName Win32_UserProfile -Filter "SID='$sid'" -ErrorAction Stop)[0]
    $statusTemp = [bool]($userProfile -and ([int]$userProfile.Status -band 1))
    $facts = [pscustomobject]@{
        IsTemp       = $statusTemp -or ($keys -notcontains $sid -and $keys -contains "$sid.bak")
        BakForUser   = $keys -contains "$sid.bak"
        BakOther     = @($keys | Where-Object { $_ -like '*.bak' -and $_ -ne "$sid.bak" }).Count
        Events       = 0
        EventsUser   = 0
        LastDaysAgo  = $null
        EventsError  = $null
    }
    try {
        $since = (Get-Date).AddDays(-$Days)
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = $ProfileEventProvider; Id = 1511, 1515; StartTime = $since } -MaxEvents 200 -ErrorAction Stop)
        $facts.Events = $events.Count
        $facts.EventsUser = @($events | Where-Object { $_.UserId -and $_.UserId.Value -eq $sid }).Count
        if ($events.Count) { $facts.LastDaysAgo = [int][math]::Floor(((Get-Date) - @($events | Sort-Object TimeCreated -Descending)[0].TimeCreated).TotalDays) }
    }
    catch {
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { $facts.EventsError = Hide-UserSid $_.Exception.Message }
    }
    $facts
}

# ---------- domain password expiry ----------

# Only for a domain account on a domain member while a domain controller answers (Applies = $false otherwise:
# then there is no card at all). Days only: msDS-UserPasswordExpiryTimeComputed already includes
# fine-grained password policies; 0 = must change at next sign-in, Int64.MaxValue = never expires.
# Whole days until the password expires, as the card says them. Pure. Still valid for part of a day = 1 (not 0, which
# the card reads as "has expired"); the moment it has passed = 0 or less.
function ConvertTo-PasswordDaysLeft {
    param([Parameter(Mandatory)][datetime]$Expiry, [Parameter(Mandatory)][datetime]$Now)
    $days = ($Expiry - $Now).TotalDays
    if ($days -gt 0) { [int][math]::Ceiling($days) } else { [int][math]::Floor($days) }
}

function Get-PasswordExpiryFacts {
    param([Parameter(Mandatory)]$User)
    $facts = [pscustomobject]@{ Applies = $false; DaysLeft = $null; NeverExpires = $false; MustChange = $false; Error = $null }
    if (-not [bool](Get-CimInstance -ClassName Win32_ComputerSystem -Property PartOfDomain -ErrorAction Stop).PartOfDomain) { return $facts }
    $sid = [string]$User.Sid
    if ($sid -notmatch '^S-1-5-21-[\d-]+$') { return $facts }
    # a local account of this PC has the PC's own account domain: no domain password
    $userDomain = (New-Object Security.Principal.SecurityIdentifier $sid).AccountDomainSid
    $local = @(Get-CimInstance -ClassName Win32_UserAccount -Filter 'LocalAccount=True' -Property SID -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ($local.Count -and (New-Object Security.Principal.SecurityIdentifier ([string]$local[0].SID)).AccountDomainSid -eq $userDomain) { return $facts }
    try { [void][DirectoryServices.ActiveDirectory.Domain]::GetComputerDomain() } catch { return $facts }     # no domain controller answers
    $facts.Applies = $true
    try {
        $entry = New-Object DirectoryServices.DirectoryEntry "LDAP://<SID=$sid>"
        $searcher = New-Object DirectoryServices.DirectorySearcher $entry, '(objectClass=user)', @('msDS-UserPasswordExpiryTimeComputed', 'userAccountControl'), ([DirectoryServices.SearchScope]::Base)
        $searcher.ClientTimeout = [TimeSpan]::FromSeconds(8)
        $found = $searcher.FindOne()
        if (-not $found) { throw 'The account was not found in the domain.' }
        $uac = [int](@($found.Properties['useraccountcontrol'])[0])
        $raw = @($found.Properties['msds-userpasswordexpirytimecomputed'])
        $value = if ($raw.Count) { [long]$raw[0] } else { $null }
        if (($uac -band 0x10000) -or $value -eq [long]::MaxValue) { $facts.NeverExpires = $true }
        elseif ($value -eq 0) { $facts.MustChange = $true; $facts.DaysLeft = 0 }
        elseif ($null -ne $value) { $facts.DaysLeft = ConvertTo-PasswordDaysLeft -Expiry ([DateTime]::FromFileTimeUtc($value)) -Now ([DateTime]::UtcNow) }
        else { throw 'The domain did not return the password expiry.' }
    }
    catch { $facts.Error = Hide-UserSid $_.Exception.GetBaseException().Message }
    $facts
}

# ---------- old profiles ----------

# Last sign-out from ProfileList (LocalProfileUnloadTime, Windows 10 1903+); Win32_UserProfile.LastUseTime
# otherwise (Windows updates touch it, so it can be too recent - never too old).
function Get-ProfileLastUse {
    param([Parameter(Mandatory)][string]$Sid, $LastUseTime)
    $key = "$ProfileListKey\$Sid"
    $high = Get-RegistryValue -Path $key -Name 'LocalProfileUnloadTimeHigh'
    $low = Get-RegistryValue -Path $key -Name 'LocalProfileUnloadTimeLow'
    if ($null -ne $high -and $null -ne $low) {
        $fileTime = ([long][uint32]$high -shl 32) -bor [long][uint32]$low
        if ($fileTime -gt 0) { return [DateTime]::FromFileTime($fileTime) }
    }
    if ($LastUseTime) { return [datetime]$LastUseTime }
    $null
}

# Bytes below $Roots within -BudgetMs; links are not followed. Complete = $false when time ran out or a folder could
# not be read (Bytes = at least); Denied = how many folders could not be read (other users' profiles need
# Administrator rights).
function Measure-ProfileBytes {
    param([string[]]$Roots, [int]$BudgetMs = 5000)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $bytes = [long]0
    $denied = 0
    $stack = New-Object System.Collections.Generic.Stack[IO.DirectoryInfo]
    foreach ($root in $Roots) { if ($root -and [IO.Directory]::Exists($root)) { $stack.Push((New-Object IO.DirectoryInfo $root)) } }
    while ($stack.Count) {
        if ($clock.ElapsedMilliseconds -gt $BudgetMs) { return [pscustomobject]@{ Bytes = $bytes; Complete = $false; Denied = $denied } }
        $dir = $stack.Pop()
        try { $entries = $dir.GetFileSystemInfos() } catch { $denied++; continue }
        foreach ($entry in $entries) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($entry -is [IO.DirectoryInfo]) { $stack.Push($entry) } else { $bytes += $entry.Length }
        }
    }
    [pscustomobject]@{ Bytes = $bytes; Complete = ($denied -eq 0); Denied = $denied }
}

# Profiles of real accounts on this PC; "old" = not used for -OldDays, not loaded, and not the signed-in user
# or the account PC Scanner runs as. Only their number and total size leave this function.
function Get-OldProfileFacts {
    param([Parameter(Mandatory)]$User, [int]$OldDays = 90, [int]$BudgetMs = 5000)
    $processSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $limit = (Get-Date).AddDays(-$OldDays)
    $profiles = @(Get-CimInstance -ClassName Win32_UserProfile -ErrorAction Stop | Where-Object { -not $_.Special -and [string]$_.SID -match '^S-1-(5-21|12-1)-' })
    $old = @($profiles | Where-Object {
            $sid = [string]$_.SID
            if ($_.Loaded -or $sid -eq $User.Sid -or $sid -eq $processSid) { return $false }
            $used = Get-ProfileLastUse -Sid $sid -LastUseTime $_.LastUseTime
            $used -and $used -lt $limit
        })
    $size = Measure-ProfileBytes -Roots @($old | ForEach-Object { [string]$_.LocalPath }) -BudgetMs $BudgetMs
    [pscustomobject]@{ Count = $profiles.Count; Old = $old.Count; OldBytes = $size.Bytes; SizeComplete = $size.Complete; SizeUnknown = ($size.Denied -gt 0 -and $size.Bytes -eq 0) }
}

# ---------- all of it ----------

function Get-AccountFacts {
    param([int]$TempEventDays = 30, [int]$OldProfileDays = 90, [int]$SizeBudgetMs = 5000)
    $user = Get-SignedInUser
    $facts = [pscustomobject]@{
        User     = [pscustomobject]@{ Source = $user.Source; OtherUser = -not $user.IsProcessUser }
        Temp     = $null; Password = $null; Profiles = $null
        Errors   = @{}
    }
    $parts = [ordered]@{
        temp     = { $facts.Temp = Get-TempProfileFacts -User $user -Days $TempEventDays }
        password = { $facts.Password = Get-PasswordExpiryFacts -User $user }
        profiles = { $facts.Profiles = Get-OldProfileFacts -User $user -OldDays $OldProfileDays -BudgetMs $SizeBudgetMs }
    }
    foreach ($name in $parts.Keys) {
        try { & $parts[$name] } catch { $facts.Errors[$name] = Hide-UserSid $_.Exception.Message }
    }
    $facts
}
