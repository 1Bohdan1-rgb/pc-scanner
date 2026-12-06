. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Printers.Collect.ps1')

# A work laptop away from the office (a domain PC on no network Windows recognises as the domain's): its office file
# server, proxy and network printer are out of reach - expected, not a pile of Warnings. In the office, or on a PC
# that is not in a domain, the same problems still show (and may be accepted as "my setting").

function New-AwayFacts {
    param([bool]$Domain = $true, [string]$Category = 'Private', [object[]]$Drives = @(), [string[]]$DeadProxy = @(), $ProfileError = $null)
    $proxy = @($DeadProxy | ForEach-Object { [pscustomobject]@{ Host = $_; Port = 8080 } })
    $reachable = @{}; foreach ($e in $proxy) { $reachable['{0}:{1}' -f $e.Host, $e.Port] = $false }
    $errors = @{}; if ($ProfileError) { $errors['profile'] = $ProfileError }
    [pscustomobject]@{
        User        = [pscustomobject]@{ Source = 'explorer'; OtherUser = $false }
        Domain      = $Domain
        Proxy       = [pscustomobject]@{
            WinHttp   = [pscustomobject]@{ Set = $false; Endpoints = @() }
            User      = [pscustomobject]@{ Set = [bool]$proxy.Count; Endpoints = $proxy; Pac = $false; PacEndpoint = $null }
            Policy    = $null; Reachable = $reachable
        }
        Drives      = $Drives
        NetProfiles = @([pscustomobject]@{ Alias = 'Wi-Fi'; Index = 9; Category = $Category })
        Hosts       = [pscustomobject]@{ Entries = 0; Block = 0; Redirect = 0; Sensitive = 0; SensitiveRedirect = 0; Moved = $false; Exists = $true }
        Dns         = @([pscustomobject]@{ Alias = 'Wi-Fi'; Manual = $false; Private = 0; Known = 0; Other = 0 })
        Vpn         = [pscustomobject]@{ Adapters = @(); Builtin = 0; BuiltinConnected = 0 }
        Errors      = $errors
    }
}
function New-MappedDrive { param([string]$Letter, [bool]$Taken = $false) [pscustomobject]@{ Letter = $Letter; HasServer = $true; LetterTaken = $Taken; Reachable = $false; Resolved = $false } }
function Get-A { param($Facts, $Id) Get-Card @(ConvertTo-AccessResults -Facts $Facts) $Id }

function New-NetPrinter { param([string]$Name, [bool]$Network = $true) [pscustomobject]@{ Name = $Name; Status = 'Offline'; Offline = $true; IsDefault = $true; IsVirtual = $false; IsNetwork = $Network } }
function New-PFacts {
    param([object[]]$Printers, $WorkNetwork = 'away', [object[]]$Jobs = @())
    [pscustomobject]@{ Service = [pscustomobject]@{ Status = 'Running'; StartType = 'Automatic' }; ServiceError = $null
        Printers = $Printers; PrintersError = $null; FromRegistry = $false; Jobs = $Jobs; JobsError = $null; Now = $script:FixedNow; WorkNetwork = $WorkNetwork }
}
function New-OldJob { param([string]$Printer) [pscustomobject]@{ Printer = $Printer; Id = 1; Status = 'Normal'; Submitted = $script:FixedNow.AddHours(-5) } }
function Get-P { param($Facts, $Id) Get-Card @(ConvertTo-PrinterResults -Facts $Facts) $Id }

Describe 'Away from the office: mapped drives and proxy' {
    It 'domain PC on a home network: office drives not reachable = Info "away from the office"' {
        $card = Get-A (New-AwayFacts -Category 'Private' -Drives @((New-MappedDrive 'S'), (New-MappedDrive 'P'))) 'nac-2-drives'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'nacDrivesAway'
        Get-ResultText $card 'whyLine' | Should Match 'not on its company network'
    }
    It 'the reconnect button is still offered (for the VPN)' {
        $results = @(ConvertTo-AccessResults -Facts (New-AwayFacts -Drives @(New-MappedDrive 'S')))
        $script:LastScan = [pscustomobject]@{ Results = $results }
        try { @(Get-OfferedFixes -Result (Get-Card $results 'nac-2-drives') | ForEach-Object Id) -contains 'reconnectDrives' | Should Be $true }
        finally { $script:LastScan = $null }
    }
    It 'domain PC on a home network: the company proxy not answering = Info' {
        $card = Get-A (New-AwayFacts -DeadProxy @('proxy.corp.local')) 'nac-1-proxy'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'nacProxyAway'
    }
    It 'real problem: IN the office (domain network) the same = Warning' {
        (Get-A (New-AwayFacts -Category 'DomainAuthenticated' -Drives @(New-MappedDrive 'S')) 'nac-2-drives').Severity | Should Be 'Warning'
        (Get-A (New-AwayFacts -Category 'DomainAuthenticated' -DeadProxy @('proxy.corp.local')) 'nac-1-proxy').Severity | Should Be 'Warning'
    }
    It 'real problem: a drive letter taken by a USB stick stays a Warning, also away' {
        (Get-A (New-AwayFacts -Drives @((New-MappedDrive 'S'), (New-MappedDrive 'E' -Taken $true))) 'nac-2-drives').Severity | Should Be 'Warning'
    }
    It 'not a domain PC: cannot tell "away" - Warning, but it may be accepted as "my setting"' {
        $card = Get-A (New-AwayFacts -Domain $false -Drives @(New-MappedDrive 'S')) 'nac-2-drives'
        $card.Severity | Should Be 'Warning'
        $card.Source = 'Live'
        Test-CanAcknowledge -Result $card | Should Be $true
        $proxy = Get-A (New-AwayFacts -Domain $false -DeadProxy @('10.0.0.1')) 'nac-1-proxy'
        $proxy.Source = 'Live'
        Test-CanAcknowledge -Result $proxy | Should Be $true
    }
    It 'network profiles not readable: never guessed "away"' {
        (Get-A (New-AwayFacts -ProfileError 'denied' -Drives @(New-MappedDrive 'S')) 'nac-2-drives').Severity | Should Be 'Warning'
    }
}

Describe 'Away from the office: network printer and its queue' {
    It 'default network printer offline away from the office = Info' {
        $card = Get-P (New-PFacts -Printers @(New-NetPrinter 'Office MFP')) 'prn-2-printers'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'prnDefaultAway'
    }
    It 'its waiting jobs away from the office = Info, not "stuck"' {
        $card = Get-P (New-PFacts -Printers @(New-NetPrinter 'Office MFP') -Jobs @(New-OldJob 'Office MFP')) 'prn-3-jobs'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'prnJobsAway'
    }
    It 'in the office: the offline printer is only offline (Info, calibrated), its stuck jobs are the real problem (Warning)' {
        (Get-P (New-PFacts -Printers @(New-NetPrinter 'Office MFP') -WorkNetwork 'office') 'prn-2-printers').TextKey | Should Be 'prnDefaultOffline'
        (Get-P (New-PFacts -Printers @(New-NetPrinter 'Office MFP') -WorkNetwork 'office' -Jobs @(New-OldJob 'Office MFP')) 'prn-3-jobs').TextKey | Should Be 'prnJobsStuck'
        (Get-P (New-PFacts -Printers @(New-NetPrinter 'Office MFP') -WorkNetwork 'office' -Jobs @(New-OldJob 'Office MFP')) 'prn-3-jobs').Severity | Should Be 'Warning'
    }
    It 'a USB printer offline: "offline" (it is here, switched off), not "away from the office"' {
        $card = Get-P (New-PFacts -Printers @(New-NetPrinter 'Desk printer' -Network $false)) 'prn-2-printers'
        $card.TextKey | Should Be 'prnDefaultOffline'
        $card.Severity | Should Be 'Info'
    }
    It 'not a domain PC: offline = Info that may be accepted as "my setting"' {
        $card = Get-P (New-PFacts -Printers @(New-NetPrinter 'Office MFP') -WorkNetwork $null) 'prn-2-printers'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'prnDefaultOffline'
        $card.Source = 'Live'
        Test-CanAcknowledge -Result $card | Should Be $true
    }
    It 'collector: which printers are network printers' {
        Test-NetworkPrinter -PortName 'WSD-1234' -Type 'Local' -Name 'MFP' | Should Be $true
        Test-NetworkPrinter -PortName 'IP_192.168.1.50' -Type 'Local' -Name 'HP' | Should Be $true
        Test-NetworkPrinter -PortName '192.168.1.50' -Type 'Local' -Name 'HP' | Should Be $true
        Test-NetworkPrinter -PortName 'x' -Type 'Connection' -Name '\\srv\MFP' | Should Be $true
        Test-NetworkPrinter -PortName 'USB001' -Type 'Local' -Name 'Canon' | Should Be $false
    }
}

Describe 'Away from the office: one away state, all cards Info' {
    It 'drives + proxy + printer + queue away = no points lost' {
        $acc = @(ConvertTo-AccessResults -Facts (New-AwayFacts -Drives @(New-MappedDrive 'S') -DeadProxy @('proxy.corp.local')))
        $prn = @(ConvertTo-PrinterResults -Facts (New-PFacts -Printers @(New-NetPrinter 'Office MFP') -Jobs @(New-OldJob 'Office MFP')))
        $cards = @((Get-Card $acc 'nac-1-proxy'), (Get-Card $acc 'nac-2-drives'), (Get-Card $prn 'prn-2-printers'), (Get-Card $prn 'prn-3-jobs'))
        @($cards | ForEach-Object Severity | Select-Object -Unique) -join ',' | Should Be 'Info'
        Get-HealthScore -Results $cards | Should Be 100
    }
    It 'texts in both languages' {
        $card = Get-A (New-AwayFacts -Drives @(New-MappedDrive 'S')) 'nac-2-drives'
        $prn = Get-P (New-PFacts -Printers @(New-NetPrinter 'Office MFP')) 'prn-2-printers'
        Set-Language -Code 'uk'
        try {
            Get-ResultText $card 'title' | Should Match 'поза офісом'
            Get-ResultText $prn 'title' | Should Match 'поза офісом'
        }
        finally { Set-Language -Code 'en' }
    }
}
