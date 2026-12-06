. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Values that cannot be true are not shown as facts: power-on hours of 20+ years (garbage SMART data), and a CPU clock
# that was not measured ("? MHz at ? % load").

function Get-WearCard { param($Hours, [object]$Temperature = 40, [object]$Wear = 5)
    $facts = New-DiskFacts -FreeGB 100 -SizeGB 476 -Temperature $Temperature -Wear $Wear
    $facts.Physical[0].Reliability.PowerOnHours = $Hours
    Get-Card @(ConvertTo-DiskResults -Facts $facts) 'disk-wear-0'
}
function New-ClockFacts {
    param($Clock, [hashtable]$Errors = @{}, [double[]]$ThrottleSeconds = @())
    [pscustomobject]@{
        Days = 30; Now = $script:FixedNow; Whea = @(); DiskEvents = @(); MemoryTest = $null
        Throttle = @($ThrottleSeconds | ForEach-Object { [pscustomobject]@{ Time = $script:FixedNow.AddDays(-2); Seconds = $_ } })
        Clock = $Clock; Bios = [pscustomobject]@{ ReleaseDate = $script:FixedNow.AddDays(-365); Version = '1.23'; Maker = 'Contoso' }
        Display = [pscustomobject]@{ Adapters = @(); Monitors = @() }; Usb = @(); Errors = $Errors; Wakes = @($script:FixedNow.AddDays(-20))
    }
}
function Get-Throttle { param($Facts) Get-Card @(ConvertTo-HardwareResults -Facts $Facts) 'hw-4-throttle' }

Describe 'SMART power-on hours: impossible numbers are "unknown"' {
    It 'the limit comes from thresholds.json (disk.maxPowerOnHours = 175000, about 20 years)' {
        Get-Threshold 'disk.maxPowerOnHours' | Should Be 175000
    }
    It 'a normal value is shown with its unit' {
        Get-ResultText (Get-WearCard 12345) 'details' | Should Match 'powered on for 12345 hours'
    }
    It '4294967295 hours (garbage) = "unknown, SMART data not reliable", never the number' {
        $text = Get-ResultText (Get-WearCard 4294967295) 'details'
        $text | Should Match 'SMART data is not reliable'
        $text | Should Not Match '4294967295'
    }
    It '175001 hours = unreliable; exactly 175000 still shown; negative = unreliable' {
        Get-ResultText (Get-WearCard 175001) 'details' | Should Match 'not reliable'
        Get-ResultText (Get-WearCard 175000) 'details' | Should Match '175000 hours'
        Get-ResultText (Get-WearCard -5) 'details' | Should Match 'not reliable'
    }
    It 'not reported = unknown' {
        Get-ResultText (Get-WearCard $null) 'details' | Should Match 'powered on for unknown'
    }
    It 'real problem: an impossible hour count does not hide a worn-out disk' {
        $card = Get-WearCard 4294967295 -Wear 95
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'diskWearWarning'
    }
    It 'Ukrainian' {
        $ok = Get-WearCard 12345; $bad = Get-WearCard 999999
        Set-Language -Code 'uk'
        try {
            Get-ResultText $ok 'details' | Should Match 'відпрацював: 12345 год'
            Get-ResultText $bad 'details' | Should Match 'дані SMART ненадійні'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'CPU clock not measured: no "?" placeholders' {
    It 'clock not readable: the card says so in words, no "?"' {
        $card = Get-Throttle (New-ClockFacts -Clock $null -Errors @{ clock = 'WMI error' })
        foreach ($part in 'title', 'summary', 'details') { Get-ResultText $card $part | Should Not Match '\?' }
        Get-ResultText $card 'details' | Should Match 'could not be measured'
    }
    It 'a clock of 0 MHz (virtual machine) is not a measurement: never "throttled", said in words' {
        $card = Get-Throttle (New-ClockFacts -Clock ([pscustomobject]@{ BaseMHz = 2400; MHz = 0; LoadPercent = 90; OnBattery = $false }))
        $card.TextKey | Should Be 'hwThrottleOK'
        Get-ResultText $card 'details' | Should Match 'could not be measured'
        $card.TextArgs.mhz | Should Be '@hw.notMeasured'
    }
    It 'real problem: a measured limit under load (confirmed by the log) is still shown with its numbers' {
        $card = Get-Throttle (New-ClockFacts -Clock ([pscustomobject]@{ BaseMHz = 2400; MHz = 1000; LoadPercent = 90; OnBattery = $false }) -ThrottleSeconds @(1800))
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'summary' | Should Be '1000 MHz at 90 % load, base 2400 MHz'
    }
    It 'Ukrainian: "not measured" in words' {
        Set-Language -Code 'uk'
        try { Get-Text -Key 'hw.notMeasured' | Should Be 'не виміряно' } finally { Set-Language -Code 'en' }
    }
}

Describe 'Windows Search starting: no "?" minutes' {
    It '"Start Pending" with the start time not readable = "a few" minutes' {
        $facts = [pscustomobject]@{
            User = [pscustomobject]@{ Source = 'explorer'; OtherUser = $false }
            Service = [pscustomobject]@{ State = 'Start Pending'; StartMode = 'Auto'; Delayed = $true; UptimeMinutes = $null }
            Index = [pscustomobject]@{ SetupDone = $true; Bytes = 1GB; NoOutlook = $false }; ErrorCount = 0; ErrorDays = 7
            Outlook = [pscustomobject]@{ Installed = $false; Profiles = 0; Checked = $true; MailIndexed = $null }
            Browser = [pscustomobject]@{ Default = 'edge'; Browsers = @() }; Errors = @{}
        }
        $card = Get-Card @(ConvertTo-SearchResults -Facts $facts) 'srch-1-service'
        Get-ResultText $card 'summary' | Should Match '^Windows started a few min ago'
    }
}
