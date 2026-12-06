. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# "System stability": the stability check's cards shown as ONE section (presentation only - severities unchanged).

function New-StabCard {
    param([string]$Id, [string]$Severity, [string]$TextKey, [hashtable]$TextArgs = @{})
    New-ScanResult -Id $Id -CheckId 'stability' -Severity $Severity -TextKey $TextKey -TextArgs $TextArgs
}
function New-OtherCard {
    param([string]$Id, [string]$CheckId, [string]$Severity)
    New-ScanResult -Id $Id -CheckId $CheckId -Severity $Severity -TextKey 'secSmb1Server'
}
function Get-ProblemStability {
    @(
        (New-StabCard 'stab-1-bsod' 'Critical' 'stabBsod' @{ count = 2; days = 30; last = '2026-11-01 10:00'; code = '0x9F'; name = 'DRIVER_POWER_STATE_FAILURE'; meaning = 'x'; list = 'x' })
        (New-StabCard 'stab-2-shutdown' 'Info' 'stabShutdownsFew' @{ count = 1; days = 30; last = '2026-11-02 10:00'; list = 'x' })
        (New-StabCard 'stab-3-dumps' 'Warning' 'stabDumps' @{ count = 2; newest = '2026-11-01 10:00'; folder = 'C:\Windows\Minidump'; days = 30 })
        (New-StabCard 'stab-4-crashes' 'Info' 'stabCrashes' @{ days = 7; total = 7; list = 'App x7' })
        (New-StabCard 'stab-5-dumpconfig' 'OK' 'stabDumpsOn' @{ mode = '@stab.dumpMode.m7'; value = '7'; folder = 'C:\Windows\Minidump'; exists = '@stab.dumpFolder.yes' })
    )
}
function Get-HealthyStability {
    @(
        (New-StabCard 'stab-1-bsod' 'OK' 'stabBsodNone' @{ days = 30 })
        (New-StabCard 'stab-2-shutdown' 'OK' 'stabShutdownsNone' @{ days = 30 })
        (New-StabCard 'stab-3-dumps' 'OK' 'stabDumpsNone' @{ folder = 'C:\Windows\Minidump' })
        (New-StabCard 'stab-4-crashes' 'OK' 'stabCrashesNone' @{ days = 7; total = 0; list = '' })
        (New-StabCard 'stab-5-dumpconfig' 'OK' 'stabDumpsOn' @{ mode = '@stab.dumpMode.m7'; value = '7'; folder = 'C:\Windows\Minidump'; exists = '@stab.dumpFolder.yes' })
    )
}

Describe 'Result sections: the layout (pure)' {
    $others = @((New-OtherCard 'sec-2-smb1' 'security' 'Critical'), (New-OtherCard 'net-1' 'network' 'Warning'), (New-OtherCard 'disk-1' 'disk' 'OK'))
    $sorted = Sort-ScanResults -Results (@(Get-ProblemStability) + $others)
    $layout = @(Get-ResultLayout -Results $sorted)

    It 'all stability cards go into ONE section; every other card stays a card' {
        @($layout | Where-Object Kind -eq 'group').Count | Should Be 1
        $group = @($layout | Where-Object Kind -eq 'group')[0]
        $group.Name | Should Be 'stability'
        @($group.Results | ForEach-Object Id | Sort-Object) -join ',' | Should Be 'stab-1-bsod,stab-2-shutdown,stab-3-dumps,stab-4-crashes,stab-5-dumpconfig'
        @($layout | Where-Object Kind -eq 'card' | ForEach-Object { $_.Result.Id } | Sort-Object) -join ',' | Should Be 'disk-1,net-1,sec-2-smb1'
    }
    It 'the section stands where its most serious card would be' {
        # Critical: security + the blue screen -> the section is among the critical cards, before the warnings
        $kinds = @($layout | ForEach-Object { if ($_.Kind -eq 'group') { 'stability' } else { $_.Result.Id } })
        $kinds.IndexOf('stability') | Should BeLessThan $kinds.IndexOf('net-1')
        $healthy = @(Get-ResultLayout -Results (Sort-ScanResults -Results (@(Get-HealthyStability) + $others)))
        $kinds = @($healthy | ForEach-Object { if ($_.Kind -eq 'group') { 'stability' } else { $_.Result.Id } })
        $kinds.IndexOf('stability') | Should BeGreaterThan $kinds.IndexOf('net-1')        # all OK: among the OK cards
    }
    It 'the severity of every item is kept as it was' {
        $group = @($layout | Where-Object Kind -eq 'group')[0]
        foreach ($r in $group.Results) { $r.Severity | Should Be (@(Get-ProblemStability) | Where-Object Id -eq $r.Id)[0].Severity }
        @($layout).Count | Should Be 4
    }
    It 'no stability card = no section' {
        @(Get-ResultLayout -Results $others | Where-Object Kind -eq 'group').Count | Should Be 0
    }
}

Describe 'Result sections: the stability summary' {
    It 'counts blue screens, shutdowns, program crashes and the dump setting from the cards' {
        $s = Get-StabilitySummary -Results (Get-ProblemStability)
        $s.Bsod | Should Be 2
        $s.BsodDays | Should Be 30
        $s.Shutdowns | Should Be 1
        $s.Crashes | Should Be 7
        $s.CrashDays | Should Be 7
        $s.Dumps | Should Be 'on'
        $s.Critical | Should Be 1
        $s.Warning | Should Be 1
        $s.OK | Should Be 3          # Info is counted with OK, as in the counters
        $s.Worst | Should Be 'Critical'
        $s.Problems | Should Be $true
        Get-StabilitySummaryText -Summary $s | Should Be 'Blue screens in 30 days: 2  ·  Unexpected shutdowns: 1  ·  Program crashes in 7 days: 7  ·  Memory dumps: on'
        Get-GroupCountsText -Summary $s | Should Be '1 critical  ·  1 warning  ·  3 OK'
    }
    It '"none" cards count 0; nothing to worry about = closed by default' {
        $s = Get-StabilitySummary -Results (Get-HealthyStability)
        $s.Bsod | Should Be 0
        $s.Shutdowns | Should Be 0
        $s.Crashes | Should Be 0
        $s.Problems | Should Be $false
        $s.Worst | Should Be 'OK'
    }
    It 'a part that could not be checked says so, instead of a number' {
        $results = @(
            (New-ScanResult -Id 'stab-1-error' -CheckId 'stability' -Severity Unknown -TextKey 'checkFailed' -TextArgs @{ check = '@stab.part.events'; message = 'x' })
            (New-StabCard 'stab-5-dumpconfig' 'Warning' 'stabDumpsOff' @{ mode = '@stab.dumpMode.m0'; value = '0'; folder = 'x'; exists = '@stab.dumpFolder.no' })
        )
        $s = Get-StabilitySummary -Results $results
        $s.Bsod | Should Be $null
        $s.Unknown | Should Be 1
        Get-StabilitySummaryText -Summary $s | Should Be 'Blue screens: not checked  ·  Unexpected shutdowns: not checked  ·  Program crashes: not checked  ·  Memory dumps: off'
    }
    It 'the texts exist in both languages' {
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'group.stability.title' | Should Match '^Стабільність системи$'
            Get-StabilitySummaryText -Summary (Get-StabilitySummary -Results (Get-ProblemStability)) | Should Match '^Синіх екранів за 30 дн\.: 2'
            Get-Text -Key 'group.show' -Arguments @{ count = 5 } | Should Match '^Показати пункти \(5\)$'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Result sections: on the real window' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Filter = $script:ActiveFilter }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    Update-UiStrings
    Mock Initialize-ToolsPanel { }
    Mock Update-BatchButton { }
    $ui = $script:UI
    $others = @((New-OtherCard 'sec-2-smb1' 'security' 'Critical'), (New-OtherCard 'net-1' 'network' 'Warning'))
    $show = {
        param([object[]]$Stability)
        $script:ResultGroupExpanded = @{}
        $results = Sort-ScanResults -Results (@($Stability) + $others)
        $script:LastScan = [pscustomobject]@{ Context = $null; Results = $results; Profile = 'work' }
        Show-ScanResults -Results $results
        @(Get-ResultGroups)[0]
    }
    try {
        It 'one section in the list; every card is still there and counted once' {
            $group = & $show (Get-ProblemStability)
            @(Get-ResultGroups).Count | Should Be 1
            @(Get-ResultCards).Count | Should Be 7
            $group.Tag.Cards.Children.Count | Should Be 5
            $ui.CriticalCount.Text | Should Be '2'          # counters per item, as before
            $ui.WarningCount.Text | Should Be '2'
            $ui.ResultsSubtitle.Text | Should Match '7'
            $group.Tag.Title.Text | Should Be 'System stability'
            $group.Tag.Summary.Text | Should Match '^Blue screens in 30 days: 2'
        }
        It 'a problem inside: open by default; all fine: closed, with "Show items (5)"' {
            $group = & $show (Get-ProblemStability)
            $group.Tag.Cards.Visibility | Should Be 'Visible'
            $group = & $show (Get-HealthyStability)
            $group.Tag.Cards.Visibility | Should Be 'Collapsed'
            $group.Tag.Toggle.Text | Should Be 'Show items (5)'
        }
        It 'the toggle opens and closes it' {
            $group = & $show (Get-HealthyStability)
            $button = $group.Tag.Toggle.Parent
            $button.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
            $group.Tag.Cards.Visibility | Should Be 'Visible'
            $group.Tag.Toggle.Text | Should Be 'Hide items'
            $button.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
            $group.Tag.Cards.Visibility | Should Be 'Collapsed'
        }
        It 'a severity filter shows the section only with a matching item, open, with only that item' {
            $group = & $show (Get-HealthyStability)
            Set-ResultFilter -Severity 'OK'
            $group.Visibility | Should Be 'Visible'
            $group.Tag.Cards.Visibility | Should Be 'Visible'
            Set-ResultFilter -Severity 'Warning'
            $group.Visibility | Should Be 'Collapsed'
            $group = & $show (Get-ProblemStability)
            Set-ResultFilter -Severity 'Warning'
            $group.Visibility | Should Be 'Visible'
            @($group.Tag.Cards.Children | Where-Object { $_.Visibility -eq 'Visible' } | ForEach-Object { $_.Tag.Id }) -join ',' | Should Be 'stab-3-dumps'
            Set-ResultFilter -Severity ''
            @($group.Tag.Cards.Children | Where-Object { $_.Visibility -eq 'Visible' }).Count | Should Be 5
        }
        It 'the cards in the section keep their severity' {
            $group = & $show (Get-ProblemStability)
            foreach ($card in $group.Tag.Cards.Children) {
                $card.Tag.Severity | Should Be (@(Get-ProblemStability) | Where-Object Id -eq $card.Tag.Id)[0].Severity
            }
        }
        It 'a card inside a closed section is opened for "show the card after a fix"' {
            $group = & $show (Get-HealthyStability)
            $card = @(Get-ResultCards | Where-Object { $_.Tag.Id -eq 'stab-5-dumpconfig' })[0]
            Show-ResultCard -Card $card
            $group.Tag.Cards.Visibility | Should Be 'Visible'
        }
    }
    finally {
        $script:UI = $saved.UI
        $script:LastScan = $saved.Last
        $script:ActiveFilter = $saved.Filter
        $script:ResultGroupExpanded = @{}
    }
}
