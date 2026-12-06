. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\System.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Performance.Collect.ps1')

# Fast Startup: "Shut down" saves Windows like hibernation, so the time since the last start (LastBootUpTime) keeps
# counting although the PC is switched off and on every day. Not a PC left running: Info. A PC that really ran (or
# slept) for days without being switched on again is still a Warning.

function New-UpFacts {
    param([double]$UptimeDays = 12, $FastBootDaysAgo = $null, $Setting = 1)
    [pscustomobject]@{
        Now = $script:FixedNow; BootTime = $script:FixedNow.AddDays(-$UptimeDays); MemoryKB = 0; Errors = @{}; Startup = @()
        FastStartup = [pscustomobject]@{ Setting = $Setting; Hibernate = $true; Policy = $null }
        LastFastBoot = $(if ($null -ne $FastBootDaysAgo) { $script:FixedNow.AddDays(-$FastBootDaysAgo) } else { $null })
    }
}
function Get-Up { param($Facts) Get-Card @(ConvertTo-PerformanceResults -Facts $Facts) 'perf-1-uptime' }

Describe 'Uptime with Fast Startup' {
    It 'kernel up 12 days, but switched on with Fast Startup this morning = Info, not "not restarted"' {
        $card = Get-Up (New-UpFacts -UptimeDays 12 -FastBootDaysAgo 0.2)
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'perfUptimeFastStartup'
        Get-ResultText $card 'whyLine' | Should Match 'does not reset'
        Get-HealthScore -Results @($card) | Should Be 100
    }
    It 'real problem: up 12 days, no Fast Startup boot since (left running / only sleep) = Warning' {
        $card = Get-Up (New-UpFacts -UptimeDays 12 -FastBootDaysAgo $null)
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'perfUptimeLong'
    }
    It 'real problem: the last Fast Startup boot is itself older than the limit = Warning' {
        (Get-Up (New-UpFacts -UptimeDays 20 -FastBootDaysAgo 10)).Severity | Should Be 'Warning'
    }
    It 'a hybrid boot BEFORE the last full start does not count (the full start is newer)' {
        (Get-Up (New-UpFacts -UptimeDays 9 -FastBootDaysAgo 9.5)).Severity | Should Be 'Warning'
    }
    It 'a short uptime stays OK' {
        (Get-Up (New-UpFacts -UptimeDays 2 -FastBootDaysAgo 0.1)).Severity | Should Be 'OK'
    }
    It 'texts in both languages' {
        $card = Get-Up (New-UpFacts -UptimeDays 12 -FastBootDaysAgo 0.2)
        Get-ResultText $card 'summary' | Should Match '\(Fast Startup\)'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'title' | Should Match 'не перезапускалася повністю 12 дн' } finally { Set-Language -Code 'en' }
    }
}

Describe 'Collector: the last Fast Startup boot (Kernel-Boot 27, boot type 1)' {
    function New-BootEvent { param([double]$DaysAgo, [int]$Type)
        [pscustomobject]@{ TimeCreated = $script:FixedNow.AddDays(-$DaysAgo); Properties = @([pscustomobject]@{ Value = $Type }) } }
    It 'the newest boot of type 1 (cold boots, type 0, ignored)' {
        Mock Get-WinEvent { @((New-BootEvent 0.5 0), (New-BootEvent 1 1), (New-BootEvent 3 1)) }
        Get-LastFastBoot | Should Be $script:FixedNow.AddDays(-1)
    }
    It 'only cold boots = $null' {
        Mock Get-WinEvent { @((New-BootEvent 0.5 0)) }
        Get-LastFastBoot | Should BeNullOrEmpty
    }
}
