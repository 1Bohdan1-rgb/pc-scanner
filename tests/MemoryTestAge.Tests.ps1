. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')

# Memory test: an OLD failed Windows Memory Diagnostic result is not Critical forever - the memory may have been
# replaced or fixed since. A recent failure still is Critical; a passed test is OK.

function New-MemFacts {
    param($Test, [object[]]$Whea = @())
    [pscustomobject]@{
        Days = 30; Now = $script:FixedNow; Whea = $Whea; DiskEvents = @(); MemoryTest = $Test; Throttle = @()
        Clock = [pscustomobject]@{ BaseMHz = 2400; MHz = 2400; LoadPercent = 10; OnBattery = $false }
        Bios = [pscustomobject]@{ ReleaseDate = $script:FixedNow.AddDays(-365); Version = '1.23'; Maker = 'Contoso' }
        Display = [pscustomobject]@{ Adapters = @(); Monitors = @() }
        Usb = @(); Errors = @{}; Wakes = @($script:FixedNow.AddDays(-20))
    }
}
function New-MemTest { param([double]$DaysAgo, [bool]$Errors) [pscustomobject]@{ Time = $script:FixedNow.AddDays(-$DaysAgo); Id = $(if ($Errors) { 1202 } else { 1201 }); Errors = $Errors } }
function Get-MemCard { param($Facts) Get-Card @(ConvertTo-HardwareResults -Facts $Facts) 'hw-3-memory' }

Describe 'Memory test: the age of a failed result' {
    It 'the limit comes from thresholds.json (hardware.memoryTestRecentDays = 30)' {
        Get-Threshold 'hardware.memoryTestRecentDays' | Should Be 30
    }
    It 'a recent failed test (3 days ago) = Critical, as before' {
        $card = Get-MemCard (New-MemFacts (New-MemTest 3 $true))
        $card.Severity | Should Be 'Critical'
        $card.TextKey | Should Be 'hwMemErrors'
    }
    It 'a failed test exactly at the limit (30 days) = still Critical' {
        (Get-MemCard (New-MemFacts (New-MemTest 30 $true))).Severity | Should Be 'Critical'
    }
    It 'an old failed test (90 days ago) = Info, "old result - test again", no points' {
        $card = Get-MemCard (New-MemFacts (New-MemTest 90 $true))
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwMemErrorsOld'
        Get-ResultText $card 'whyLine' | Should Match 'replaced or fixed'
        Get-ResultText $card 'next' | Should Match 'memory test again'
        Get-HealthScore -Results @($card) | Should Be 100
        @(Get-OfferedFixes -Result $card | ForEach-Object Id) -contains 'memoryTest' | Should Be $true
    }
    It 'an old failed test with WHEA memory errors since = Warning (new evidence: test advised)' {
        $card = Get-MemCard (New-MemFacts (New-MemTest 90 $true) @([pscustomobject]@{ Time = $script:FixedNow.AddDays(-2); Id = 47; Source = 'whea'; Target = '' }))
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hwMemAdvised'
    }
    It 'a passed test = OK, recent or old' {
        (Get-MemCard (New-MemFacts (New-MemTest 3 $false))).Severity | Should Be 'OK'
        (Get-MemCard (New-MemFacts (New-MemTest 200 $false))).Severity | Should Be 'OK'
    }
    It 'no test result = Info, as before' {
        (Get-MemCard (New-MemFacts $null)).TextKey | Should Be 'hwMemNone'
    }
    It 'texts in both languages' {
        $card = Get-MemCard (New-MemFacts (New-MemTest 90 $true))
        Get-ResultText $card 'details' | Should Match 'older than 30 days'
        Set-Language -Code 'uk'
        try {
            Get-ResultText $card 'title' | Should Match 'Давній тест пам’яті'
            Get-ResultText $card 'whyLine' | Should Match 'могли вже замінити чи виправити'
            Get-ResultText $card 'next' | Should Match 'Запустіть тест пам’яті ще раз'
        }
        finally { Set-Language -Code 'en' }
    }
}
