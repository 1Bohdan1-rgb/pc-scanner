. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Corrected WHEA errors (17 / 19 / 47) are logged routinely on healthy hardware: one or two are Info, only
# repetition escalates. A fatal error (18) and a steady stream stay Critical.

function New-Whea { param([int]$Id, [double]$HoursAgo) [pscustomobject]@{ Time = $script:FixedNow.AddHours(-$HoursAgo); Id = $Id } }
function New-WheaFacts { param([object[]]$Whea)
    [pscustomobject]@{
        Days = 30; Now = $script:FixedNow; Whea = $Whea; DiskEvents = @(); MemoryTest = $null; Throttle = @()
        Clock = [pscustomobject]@{ BaseMHz = 2400; MHz = 2400; LoadPercent = 10; OnBattery = $false }
        Bios = [pscustomobject]@{ ReleaseDate = $script:FixedNow.AddDays(-365); Version = '1'; Maker = 'Contoso' }
        Display = [pscustomobject]@{ Adapters = @(); Monitors = @() }; Usb = @(); Errors = @{}; Wakes = @($script:FixedNow.AddDays(-20))
    }
}
function Get-WheaCard { param([object[]]$Whea) Get-Card @(ConvertTo-HardwareResults -Facts (New-WheaFacts $Whea)) 'hw-1-whea' }
# $Count corrected errors a few minutes apart, $DaysAgo days back (noon of that day, FixedNow is 12:00)
function New-WheaBurst { param([int]$Count, [int]$DaysAgo, [int]$Id = 17) for ($i = 0; $i -lt $Count; $i++) { New-Whea $Id (24 * $DaysAgo + $i * 0.1) } }

Describe 'WHEA: one corrected error is routine, not Critical' {
    foreach ($id in 17, 19, 47) {
        It "one corrected $id this week = Info, costs no points" {
            $card = Get-WheaCard @((New-Whea $id 5))
            $card.Severity | Should Be 'Info'
            $card.TextKey | Should Be 'hwWheaCorrected'
            Get-HealthScore -Results @($card) | Should Be 100
        }
    }
    It 'two corrected on two days this week = still Info' {
        (Get-WheaCard @((New-Whea 17 10), (New-Whea 19 60))).Severity | Should Be 'Info'
    }
    It 'four corrected within a day (below the burst of 5) = Info' {
        (Get-WheaCard @(New-WheaBurst 4 1)).Severity | Should Be 'Info'
    }
}

Describe 'WHEA: repetition escalates to Warning' {
    It 'a burst: 5 corrected within 24 hours = Warning' {
        $card = Get-WheaCard @(New-WheaBurst 5 2)
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hwWheaBurst'
        $card.TextArgs.burst | Should Be 5
    }
    It 'the burst window slides across midnight (3 late + 2 early next day, 5 within 24 h) = Warning' {
        $events = @((New-Whea 17 40), (New-Whea 17 39), (New-Whea 17 38), (New-Whea 17 26), (New-Whea 17 25))
        (Get-WheaCard $events).Severity | Should Be 'Warning'
    }
    It '5 corrected spread over 5 weeks (one a week, never 3 days in a week) = Info' {
        (Get-WheaCard @(0..4 | ForEach-Object { New-Whea 17 (24 * 7 * $_ + 30) })).Severity | Should Be 'Info'
    }
    It 'corrected errors on 3 different days this week = Warning (recurring)' {
        $card = Get-WheaCard @((New-Whea 17 2), (New-Whea 17 26), (New-Whea 19 50))
        $card.Severity | Should Be 'Warning'
        $card.TextArgs.repeatDays | Should Be 3
    }
    It 'an old burst (20 days ago) still counts as a Warning in the period' {
        (Get-WheaCard @(New-WheaBurst 6 20)).Severity | Should Be 'Warning'
    }
}

Describe 'WHEA: fatal and a steady stream stay Critical' {
    It 'fatal 18 = Critical, even alone and 25 days ago' {
        $card = Get-WheaCard @((New-Whea 18 (24 * 25)))
        $card.Severity | Should Be 'Critical'
        $card.TextKey | Should Be 'hwWhea'
        $card.TextArgs.fatal | Should Be 1
    }
    It 'fatal 18 among corrected ones = Critical' {
        (Get-WheaCard @((New-Whea 17 3), (New-Whea 18 50))).Severity | Should Be 'Critical'
    }
    It 'bursts on 3 different days this week (real failing part) = Critical' {
        $card = Get-WheaCard @((New-WheaBurst 5 1) + (New-WheaBurst 6 3) + (New-WheaBurst 5 5 -Id 19))
        $card.Severity | Should Be 'Critical'
        $card.TextKey | Should Be 'hwWheaStream'
        $card.TextArgs.floodDays | Should Be 3
    }
    It 'bursts on 2 days only = Warning, not yet Critical' {
        (Get-WheaCard @((New-WheaBurst 5 1) + (New-WheaBurst 5 3))).Severity | Should Be 'Warning'
    }
}

Describe 'WHEA: limits, burst size and texts' {
    It 'limits come from thresholds.json' {
        $script:HardwareLimits.WheaBurstCount | Should Be 5
        $script:HardwareLimits.WheaBurstHours | Should Be 24
        $script:HardwareLimits.WheaRepeatDays | Should Be 3
        $script:HardwareLimits.WheaFloodDays | Should Be 3
    }
    It 'Get-WheaBurstSize: the most events inside one window, unsorted input' {
        Get-WheaBurstSize -Events @((New-Whea 17 1), (New-Whea 17 100), (New-Whea 17 2), (New-Whea 17 30)) -Hours 24 | Should Be 2
        Get-WheaBurstSize -Events @() -Hours 24 | Should Be 0
    }
    It 'the reliability view is offered on every WHEA card' {
        foreach ($key in 'hwWhea', 'hwWheaStream', 'hwWheaBurst', 'hwWheaCorrected') { $script:FixRegistry['openReliability'].OfferedFor -contains $key | Should Be $true }
    }
    It 'texts in both languages' {
        $card = Get-WheaCard @((New-Whea 17 5))
        Get-ResultText $card 'title' | Should Be '1 corrected hardware error(s) in the last 30 days'
        Set-Language -Code 'uk'
        try {
            Get-ResultText $card 'title' | Should Be 'Виправлених апаратних помилок за 30 днів: 1'
            Get-ResultText (Get-WheaCard @(New-WheaBurst 5 1)) 'details' | Should Match 'до 5 за 24 год'
        }
        finally { Set-Language -Code 'en' }
    }
}
