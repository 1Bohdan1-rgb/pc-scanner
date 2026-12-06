. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')

# A standard Windows PC must not get warnings for its defaults: AutoRun on, the Domain firewall profile of a PC that is
# not in a domain, a program called "bilateral...", Windows Search still starting, six browser caches. The real
# problems next to them still show.

function New-SecFacts {
    param([bool[]]$Firewall = @($true, $true, $true), $PartOfDomain = $null, [string[]]$Installed = @('Microsoft Edge'), [object]$AutoRunMachine = 255)
    $names = 'Domain', 'Private', 'Public'
    [pscustomobject]@{
        Firewall  = [pscustomobject]@{
            Profiles     = @(for ($i = 0; $i -lt 3; $i++) { [pscustomobject]@{ Name = $names[$i]; Enabled = $Firewall[$i]; PolicyOff = $false } })
            ThirdParty   = @(); PartOfDomain = $PartOfDomain
        }
        Uac       = [pscustomobject]@{ EnableLUA = 1; ConsentPromptBehaviorAdmin = 5; PromptOnSecureDesktop = 1 }
        Smb1      = [pscustomobject]@{ Feature = 2; Client = 2; Server = 2; ServerConfig = $false }
        Rdp       = [pscustomobject]@{ Enabled = $false; Nla = $true; NlaPolicy = $false }
        AutoLogon = [pscustomobject]@{ Enabled = $false; PasswordStored = $false }
        Accounts  = [pscustomobject]@{ Accounts = @(); Joined = $false; DirectoryCount = 0; DirectoryAdmin = $false; ConsoleAdmin = $false; Error = $null; MembersError = $null; Blocks = @{} }
        AutoRun   = [pscustomobject]@{ Machine = $AutoRunMachine; User = $null; DisableAutoplay = $false }
        Lock      = [pscustomobject]@{ InactivitySec = 600; Saver = $null; SaverPolicy = $false; SleepSec = 0; WakeLock = 1 }
        Installed = $Installed
        Errors    = @{}
    }
}
function Get-S { param($Facts, $Id) Get-Card @(ConvertTo-SecurityResults -Facts $Facts) $Id }

function New-SrchFacts {
    param([string]$State = 'Running', [string]$StartMode = 'Auto', $UptimeMinutes = 600, [object[]]$Browsers = @())
    [pscustomobject]@{
        User    = [pscustomobject]@{ Source = 'explorer'; OtherUser = $false }
        Service = [pscustomobject]@{ State = $State; StartMode = $StartMode; Delayed = $true; UptimeMinutes = $UptimeMinutes }
        Index   = [pscustomobject]@{ SetupDone = $true; Bytes = 1GB; NoOutlook = $false }
        ErrorCount = 0; ErrorDays = 7
        Outlook = [pscustomobject]@{ Installed = $false; Profiles = 0; Checked = $true; MailIndexed = $null }
        Browser = [pscustomobject]@{ Default = 'edge'; Browsers = $Browsers }
        Errors  = @{}
    }
}
function New-Brw { param([string]$Kind, [long]$Bytes) [pscustomobject]@{ Kind = $Kind; CacheBytes = $Bytes; Running = $false } }
function Get-R { param($Facts, $Id) Get-Card @(ConvertTo-SearchResults -Facts $Facts) $Id }

Describe 'Standard Windows: AutoRun from media' {
    It 'AutoRun / AutoPlay on (the Windows default) = Info, not a Warning' {
        $card = Get-S (New-SecFacts -AutoRunMachine $null) 'sec-7-autorun'
        $card.Severity | Should Be 'Info'
        Get-HealthScore -Results @($card) | Should Be 100
    }
}

Describe 'Standard Windows: the Domain firewall profile on a PC that is not in a domain' {
    It 'only the Domain profile off, PC not in a domain = OK (that profile is never used), said on the card' {
        $card = Get-S (New-SecFacts -Firewall @($false, $true, $true) -PartOfDomain $false) 'sec-0-firewall'
        $card.Severity | Should Be 'OK'
        $card.TextKey | Should Be 'secFirewallOnNoDomain'
        Get-ResultText $card 'details' | Should Match 'not in a domain'
    }
    It 'real problem: the Domain profile off on a DOMAIN PC = Warning' {
        (Get-S (New-SecFacts -Firewall @($false, $true, $true) -PartOfDomain $true) 'sec-0-firewall').Severity | Should Be 'Warning'
    }
    It 'real problem on a PC without a domain: Private off = Warning; Public off, or both = Critical' {
        (Get-S (New-SecFacts -Firewall @($true, $false, $true) -PartOfDomain $false) 'sec-0-firewall').Severity | Should Be 'Warning'
        (Get-S (New-SecFacts -Firewall @($true, $true, $false) -PartOfDomain $false) 'sec-0-firewall').Severity | Should Be 'Critical'
        (Get-S (New-SecFacts -Firewall @($false, $false, $false) -PartOfDomain $false) 'sec-0-firewall').Severity | Should Be 'Critical'
    }
    It 'domain membership not known: counted as before (Domain off = Warning)' {
        (Get-S (New-SecFacts -Firewall @($false, $true, $true) -PartOfDomain $null) 'sec-0-firewall').Severity | Should Be 'Warning'
    }
}

Describe 'Standard Windows: remote tools by whole names, not letters inside a word' {
    It '"bilateral" / "Collateral Manager" are not Atera' {
        @(Get-RemoteAccessTools -Names @('Bilateral Filter Tool', 'Collateral Manager', 'bilateral')).Count | Should Be 0
    }
    It 'real problem: the Atera agent (program or service) is still found' {
        Get-RemoteAccessTools -Names @('AteraAgent') | Should Be 'Atera'
        Get-RemoteAccessTools -Names @('Atera Agent') | Should Be 'Atera'
        (Get-S (New-SecFacts -Installed @('AteraAgent')) 'sec-9-remote').Severity | Should Be 'Warning'
    }
    It 'other tools still match at a word start (TeamViewer, AnyDesk), not inside another word' {
        Get-RemoteAccessTools -Names @('TeamViewer Host') | Should Be 'TeamViewer'
        Get-RemoteAccessTools -Names @('AnyDesk') | Should Be 'AnyDesk'
        @(Get-RemoteAccessTools -Names @('MyAnyDeskHelperXYZ')).Count | Should Be 0
    }
}

Describe 'Standard Windows: Windows Search right after start' {
    It 'the threshold comes from thresholds.json (search.startGraceMinutes = 10)' {
        Get-Threshold 'search.startGraceMinutes' | Should Be 10
    }
    It 'not running yet, Windows started 3 minutes ago (automatic start) = Info "still starting"' {
        $card = Get-R (New-SrchFacts -State 'Stopped' -UptimeMinutes 3) 'srch-1-service'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'srchServiceStarting'
    }
    It '"Start Pending" right after the start = Info' {
        (Get-R (New-SrchFacts -State 'Start Pending' -UptimeMinutes 5) 'srch-1-service').TextKey | Should Be 'srchServiceStarting'
    }
    It 'real problem: still stopped an hour after the start = Warning; disabled = Warning even right after start' {
        (Get-R (New-SrchFacts -State 'Stopped' -UptimeMinutes 60) 'srch-1-service').Severity | Should Be 'Warning'
        (Get-R (New-SrchFacts -State 'Stopped' -StartMode 'Disabled' -UptimeMinutes 2) 'srch-1-service').TextKey | Should Be 'srchServiceDisabled'
    }
    It 'real problem: a service set to start by hand is not "starting" = Warning' {
        (Get-R (New-SrchFacts -State 'Stopped' -StartMode 'Manual' -UptimeMinutes 2) 'srch-1-service').Severity | Should Be 'Warning'
    }
}

Describe 'Standard Windows: browser caches = ONE card' {
    $six = @((New-Brw 'edge' 300MB), (New-Brw 'chrome' 200MB), (New-Brw 'firefox' 100MB), (New-Brw 'opera' 50MB), (New-Brw 'operagx' 40MB), (New-Brw 'brave' 30MB))
    It 'six browsers, all small = one OK card listing every browser with its size' {
        $results = @(ConvertTo-SearchResults -Facts (New-SrchFacts -Browsers $six))
        $cache = @($results | Where-Object { $_.Id -like 'brw-*' -and $_.Id -ne 'brw-1-default' })
        $cache.Count | Should Be 1
        $cache[0].Severity | Should Be 'OK'
        Get-ResultText $cache[0] 'details' | Should Match 'Edge 300 MB.*Chrome 200 MB.*Brave 30 MB'
    }
    It 'real problem: two large caches = ONE Warning naming both (one penalty, not two)' {
        $big = @((New-Brw 'edge' 3GB), (New-Brw 'chrome' 4GB), (New-Brw 'firefox' 100MB))
        $results = @(ConvertTo-SearchResults -Facts (New-SrchFacts -Browsers $big))
        $card = Get-Card $results 'brw-2-cache'
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'title' | Should Match 'Microsoft Edge, Google Chrome'
        Get-HealthScore -Results @($results | Where-Object { $_.Id -like 'brw-*' }) | Should Be 96
    }
}

Describe 'Standard Windows: texts in both languages' {
    It 'Ukrainian texts' {
        $fw = Get-S (New-SecFacts -Firewall @($false, $true, $true) -PartOfDomain $false) 'sec-0-firewall'
        $srch = Get-R (New-SrchFacts -State 'Stopped' -UptimeMinutes 3) 'srch-1-service'
        $brw = Get-R (New-SrchFacts -Browsers @((New-Brw 'edge' 300MB))) 'brw-2-cache'
        Set-Language -Code 'uk'
        try {
            Get-ResultText $fw 'details' | Should Match 'не входить у домен'
            Get-ResultText $srch 'title' | Should Match 'ще запускається'
            Get-ResultText $brw 'details' | Should Match 'Усі браузери: Microsoft Edge 300'
        }
        finally { Set-Language -Code 'en' }
    }
}
