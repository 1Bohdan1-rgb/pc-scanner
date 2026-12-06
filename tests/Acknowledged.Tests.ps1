. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# "This is my setting": an intended Warning / Info setting is accepted per PC and shown as Info - never a Critical
# finding, never hardware.

function New-Finding { param([string]$Id, [string]$Key, [string]$Severity = 'Warning', [string]$CheckId = 'security', [string]$Source = 'Live')
    New-ScanResult -Id $Id -CheckId $CheckId -Severity $Severity -TextKey $Key -Source $Source }

Describe 'My setting: which findings can be accepted' {
    It 'a listed setting rated Warning or Info can' {
        Test-CanAcknowledge -Result (New-Finding 'sec-1-uac' 'secUacNoPrompt') | Should Be $true
        Test-CanAcknowledge -Result (New-Finding 'nac-3-profile' 'nacNetPublic' 'Info' 'access') | Should Be $true
    }
    It 'Critical: only a kiosk''s sign-in, with a warning - never Defender or the firewall switched off' {
        Test-CanAcknowledge -Result (New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Critical') | Should Be $true
        foreach ($level in 'Critical', 'Warning', 'Info') {
            Test-CanAcknowledge -Result (New-Finding 'def-1-protection' 'defRealtimeOff' $level 'defender') | Should Be $false
            foreach ($key in 'secFirewallOff', 'secFirewallPolicy', 'secFirewallStopped') {
                Test-CanAcknowledge -Result (New-Finding 'sec-0-firewall' $key $level) | Should Be $false
            }
        }
        # with another firewall active there is nothing unprotected about it
        Test-CanAcknowledge -Result (New-Finding 'sec-0-firewall' 'secFirewallThirdParty' 'Info') | Should Be $true
        Test-AcknowledgeNeedsWarning -Result (New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Critical') | Should Be $true
        Test-AcknowledgeNeedsWarning -Result (New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Warning') | Should Be $false
        Test-CanAcknowledge -Result (New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Warning') | Should Be $true
        # every other Critical finding: never, also a listed setting
        Test-CanAcknowledge -Result (New-Finding 'sec-1-uac' 'secUacOff' 'Critical') | Should Be $false
        Test-CanAcknowledge -Result (New-Finding 'sec-1-uac' 'secUacNoPrompt' 'Critical') | Should Be $false
        foreach ($key in $script:AcknowledgeableCriticalKeys) { $script:AcknowledgeableKeys -contains $key | Should Be $true }
    }
    It 'faults are never a setting: hardware, disks (SMART), file damage, blue screens, updates, Defender signatures / threats' {
        foreach ($f in @(
                (New-Finding 'hw-2-disk' 'hwDiskErrorsMild' 'Warning' 'hardware'), (New-Finding 'disk-health-0' 'diskHealthBad' 'Warning' 'disk'),
                (New-Finding 'disk-health-0' 'diskHealthBad' 'Critical' 'disk'), (New-Finding 'disk-wear-0' 'diskWearWarning' 'Warning' 'disk'),
                (New-Finding 'sys-1-integrity' 'sysBroken' 'Critical' 'integrity'), (New-Finding 'sys-1-integrity' 'sysRepairable' 'Warning' 'integrity'),
                (New-Finding 'stab-1-bsod' 'stabBsodOnce' 'Warning' 'stability'), (New-Finding 'stab-1-bsod' 'stabBsod' 'Critical' 'stability'),
                (New-Finding 'hw-1-whea' 'hwWhea' 'Critical' 'hardware'), (New-Finding 'hw-4-memory' 'hwMemErrors' 'Critical' 'hardware'),
                (New-Finding 'wu-1-last' 'wuLastOld' 'Warning' 'updates'), (New-Finding 'def-2-signatures' 'defSigOld' 'Warning' 'defender'),
                (New-Finding 'def-2-signatures' 'defSigVeryOld' 'Critical' 'defender'), (New-Finding 'def-4-threats' 'defThreats' 'Critical' 'defender'),
                (New-Finding 'bat-1-health' 'batHealthWorn' 'Warning' 'battery'))) {
            Test-CanAcknowledge -Result $f | Should Be $false
            { Set-Acknowledgement -Result $f -On $true -Machine 'guid:test' } | Should Throw 'cannot be accepted'
        }
    }
    It 'audit 1.2: features switched off on purpose and the milder sides of listed choices can, at the level their check gives' {
        foreach ($f in @(
                (New-Finding 'srch-1-service' 'srchServiceDisabled' 'Warning' 'search'), (New-Finding 'stab-3-dumps' 'stabDumpsOff' 'Warning' 'stability'),
                (New-Finding 'time-2-service' 'timeServiceDisabled' 'Warning' 'time'), (New-Finding 'aud-4-privacy' 'audPrivacyBlocked' 'Warning' 'audio'),
                (New-Finding 'od-2-kfm' 'odKfmOff' 'Warning' 'onedrive'), (New-Finding 'od-2-kfm' 'odKfmOff' 'Info' 'onedrive'),
                (New-Finding 'sec-7-rdp' 'secRdpOn' 'Info'), (New-Finding 'perf-6-pagefile' 'perfPagefileOffBigRam' 'Info' 'performance'),
                (New-Finding 'nac-5-dns' 'nacDnsManual' 'Info' 'access'), (New-Finding 'time-4-keyboard' 'timeKeyboardUs' 'Info' 'time'),
                (New-Finding 'usr-2-password' 'usrPasswordNever' 'Info' 'account'), (New-Finding 'off-5-teams' 'offTeamsClassic' 'Info' 'office'),
                (New-Finding 'od-1-account' 'odPersonalOnly' 'Info' 'onedrive'))) {
            Test-CanAcknowledge -Result $f | Should Be $true
        }
    }
    It 'audit 1.2: the same feature failing, a size, a risk or a passing state cannot' {
        foreach ($f in @(
                (New-Finding 'srch-1-service' 'srchServiceStopped' 'Warning' 'search'), (New-Finding 'time-1-offset' 'timeOffsetBad' 'Critical' 'time'),
                (New-Finding 'od-3-sync' 'odSyncSigns' 'Warning' 'onedrive'), (New-Finding 'srch-2-index' 'srchIndexLarge' 'Warning' 'search'),
                (New-Finding 'brw-2-cache' 'brwCacheLarge' 'Warning' 'search'), (New-Finding 'sup-5-office' 'supOfficeEnded' 'Warning' 'support'),
                (New-Finding 'usr-3-profiles' 'usrProfilesOld' 'Warning' 'account'), (New-Finding 'aud-2-speaker' 'audSpeakerMuted' 'Warning' 'audio'),
                (New-Finding 'aud-3-mic' 'audMicInactive' 'Warning' 'audio'), (New-Finding 'aud-1-playback' 'audNoPlayback' 'Warning' 'audio'),
                (New-Finding 'nac-5-dns' 'nacDnsDomainPublic' 'Warning' 'access'), (New-Finding 'wu-3-service' 'wuServiceDisabled' 'Warning' 'updates'))) {
            Test-CanAcknowledge -Result $f | Should Be $false
            { Set-Acknowledgement -Result $f -On $true -Machine 'guid:test' } | Should Throw 'cannot be accepted'
        }
    }
    It 'not another PC''s results, not demo cards' {
        Test-CanAcknowledge -Result (New-Finding 'sec-1-uac' 'secUacNoPrompt' -Source 'Remote') | Should Be $false
        Test-CanAcknowledge -Result (New-Finding 'sec-1-uac' 'secUacNoPrompt' -Source 'Mock') | Should Be $false
    }
    It 'every listed key is a real finding text in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try { foreach ($key in $script:AcknowledgeableKeys) { $script:Strings.ContainsKey("result.$key.title") | Should Be $true } }
            finally { Set-Language -Code 'en' }
        }
    }
}

Describe 'My setting: accepted, kept between scans, and back again' {
    $saved = $script:Paths.Acknowledged
    $script:Paths.Acknowledged = Join-Path $TestDrive 'acknowledged.json'
    try {
        It 'accepted: the next scan shows it as Info "accepted", no alarm, no health-score penalty' {
            Set-Acknowledgement -Result (New-Finding 'sec-1-uac' 'secUacNoPrompt') -On $true
            $next = @(New-Finding 'sec-1-uac' 'secUacNoPrompt'; New-Finding 'perf-4-startup' 'perfStartupMany' 'Warning' 'performance')     # a fresh scan
            $shown = @(Apply-Acknowledgements -Results $next)
            $uac = @($shown | Where-Object Id -eq 'sec-1-uac')[0]
            $uac.Severity | Should Be 'Info'
            $uac.Acknowledged | Should Be $true
            $uac.OriginalSeverity | Should Be 'Warning'
            (@($shown | Where-Object Id -eq 'perf-4-startup')[0]).Severity | Should Be 'Warning'
            Get-HealthScore -Results $shown | Should Be 96         # only the startup warning costs points
        }
        It 'kept in the file between runs of the program' {
            Test-Path $script:Paths.Acknowledged | Should Be $true
            $records = @(Get-MyAcknowledgements)
            $records.Count | Should Be 1
            $records[0].id | Should Be 'sec-1-uac'
            $records[0].key | Should Be 'secUacNoPrompt'
        }
        It 'only on this PC: another PC on the same stick does not see it' {
            @(Get-MyAcknowledgements -Machine 'guid:other-machine' -Pc 'OTHER-PC').Count | Should Be 0
            $other = @(Apply-Acknowledgements -Results @(New-Finding 'sec-1-uac' 'secUacNoPrompt') -Records @(Get-MyAcknowledgements -Machine 'guid:other-machine' -Pc 'OTHER-PC'))
            $other[0].Severity | Should Be 'Warning'
        }
        It 'the same setting rated Critical later is a problem again' {
            Set-Acknowledgement -Result (New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Warning') -On $true
            $later = @(Apply-Acknowledgements -Results @(New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Critical'))
            $later[0].Severity | Should Be 'Critical'
            $later[0].PSObject.Properties['Acknowledged'] | Should BeNullOrEmpty
        }
        It 'a finding that changed (other text key) is shown again' {
            $changed = @(Apply-Acknowledgements -Results @(New-Finding 'sec-1-uac' 'secAdminDaily'))
            $changed[0].Severity | Should Be 'Warning'
        }
        It 'a Critical finding that is not a protection setting, or hardware, cannot be accepted, even by calling it directly' {
            { Set-Acknowledgement -Result (New-Finding 'sec-1-uac' 'secUacOff' 'Critical') -On $true } | Should Throw
            { Set-Acknowledgement -Result (New-Finding 'hw-2-disk' 'hwDiskErrorsMild' 'Warning' 'hardware') -On $true } | Should Throw
        }
        It 'counted as a problem again: back to Warning at once and in the next scan' {
            $current = @(Apply-Acknowledgements -Results @(New-Finding 'sec-1-uac' 'secUacNoPrompt'))
            $current[0].Severity | Should Be 'Info'
            Set-Acknowledgement -Result $current[0] -On $false
            $again = @(Apply-Acknowledgements -Results $current)        # the same objects on screen
            $again[0].Severity | Should Be 'Warning'
            $again[0].Acknowledged | Should Be $false
            @(Get-MyAcknowledgements | Where-Object id -eq 'sec-1-uac').Count | Should Be 0
        }
        It 'an unreadable file: nothing is treated as accepted' {
            Set-Content -LiteralPath $script:Paths.Acknowledged -Value '{ not json' -Encoding UTF8
            @(Get-MyAcknowledgements).Count | Should Be 0
            (@(Apply-Acknowledgements -Results @(New-Finding 'sec-4-autologon' 'secAutoLogonPassword')))[0].Severity | Should Be 'Warning'
        }
    }
    finally { $script:Paths.Acknowledged = $saved }
}

Describe 'My setting: on the real window, in the ticket and the report' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Path = $script:Paths.Acknowledged }
    $script:Paths.Acknowledged = Join-Path $TestDrive 'ack-ui.json'
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    Update-UiStrings
    Mock Initialize-ToolsPanel { }
    Mock Update-BatchButton { }
    $show = {
        $results = @((New-Finding 'sec-1-uac' 'secUacNoPrompt'), (New-Finding 'hw-2-disk' 'hwDiskErrorsMild' 'Warning' 'hardware'), (New-Finding 'sec-1b' 'secUacOff' 'Critical'))
        $script:LastScan = [pscustomobject]@{ Context = $null; Results = $results; Profile = 'work'; Mode = 'Quick'; Started = (Get-Date); Finished = (Get-Date) }
        Show-ScanResults -Results $results
    }
    $buttons = { param($Id) $card = @(Get-ResultCards | Where-Object { $_.Tag.Id -eq $Id })[0]; @($card.FindName('FixButtons').Children | Where-Object { $_.Tag -is [hashtable] -and $_.Tag.Acknowledge }) }
    try {
        It 'the button is on the setting (Warning) only - not on hardware, not on a Critical finding' {
            & $show
            @(& $buttons 'sec-1-uac').Count | Should Be 1
            (& $buttons 'sec-1-uac')[0].Content.Text | Should Be 'This is my setting'
            @(& $buttons 'hw-2-disk').Count | Should Be 0
            @(& $buttons 'sec-1b').Count | Should Be 0
        }
        It 'accepting it (after the confirmation): the card says "Accepted by you", the counters change, and it can be turned back' {
            Mock Show-ConfirmDialog { $true }
            & $show
            $script:UI.WarningCount.Text | Should Be '2'
            Invoke-AcknowledgeFinding -ResultId 'sec-1-uac' -On $true
            $script:UI.WarningCount.Text | Should Be '1'
            $card = @(Get-ResultCards | Where-Object { $_.Tag.Id -eq 'sec-1-uac' })[0]
            $card.FindName('SeverityText').Text | Should Be 'Accepted by you'
            $card.FindName('FixStatus').Text | Should Match '^Marked by you as an intended setting'
            (& $buttons 'sec-1-uac')[0].Content.Text | Should Be 'Count it as a problem again'
            Get-TicketSummary | Should Match 'accepted by the user as intended'
            Invoke-AcknowledgeFinding -ResultId 'sec-1-uac' -On $false
            $script:UI.WarningCount.Text | Should Be '2'
        }
        It 'cancelled in the confirmation: nothing is remembered' {
            Mock Show-ConfirmDialog { $false }
            & $show
            Invoke-AcknowledgeFinding -ResultId 'sec-1-uac' -On $true
            @(Get-MyAcknowledgements).Count | Should Be 0
        }
        It 'the report marks it as accepted by the user' {
            $r = New-Finding 'sec-1-uac' 'secUacNoPrompt'
            $r | Add-Member -NotePropertyName Acknowledged -NotePropertyValue $true -Force
            $r | Add-Member -NotePropertyName OriginalSeverity -NotePropertyValue 'Warning' -Force
            $r.Severity = 'Info'
            $html = New-ReportCard -Result $r
            $html | Should Match 'Accepted by you'
            $html | Should Match 'the check rates it: Warning'
        }
        It 'the texts exist in both languages' {
            Set-Language -Code 'uk'
            try {
                Get-Text -Key 'card.ack.button' | Should Match '^Це моє налаштування$'
                Get-Text -Key 'card.ack.undo' | Should Match '^Повернути як проблему$'
                Get-Text -Key 'severity.acknowledged' | Should Match '^Визнано вами$'
                Get-Text -Key 'card.ack.note' | Should Match '^Позначено вами як свідоме налаштування'
                Get-Text -Key 'group.mine.title' | Should Be 'Ваші налаштування'
                foreach ($key in 'criticalTitle', 'criticalText', 'criticalButton') { $script:Strings.ContainsKey("card.ack.$key") | Should Be $true }
            }
            finally { Set-Language -Code 'en' }
        }
        It 'accepted: the card moves to the section "Your settings" at the end of the list (opened), and back' {
            Mock Show-ConfirmDialog { $true }
            Remove-Item -LiteralPath $script:Paths.Acknowledged -ErrorAction SilentlyContinue
            $script:ResultGroupExpanded = @{}
            & $show
            @(Get-ResultGroups | Where-Object { $_.Tag.Group -eq 'mine' }).Count | Should Be 0
            Invoke-AcknowledgeFinding -ResultId 'sec-1-uac' -On $true
            $children = @($script:UI.ResultsPanel.Children)
            $last = $children[$children.Count - 1]
            $last.Tag.Group | Should Be 'mine'
            $last.Tag.Title.Text | Should Be 'Your settings'
            $last.Tag.Counts.Text | Should Be '1 accepted by you'
            $last.Tag.Cards.Visibility | Should Be 'Visible'
            @($last.Tag.Cards.Children | ForEach-Object { $_.Tag.Id }) -join ',' | Should Be 'sec-1-uac'
            @($children | Where-Object { -not ($_.Tag -is [hashtable] -and $_.Tag.Group) } | ForEach-Object { $_.Tag.Id }) -contains 'sec-1-uac' | Should Be $false
            Invoke-AcknowledgeFinding -ResultId 'sec-1-uac' -On $false
            @(Get-ResultGroups | Where-Object { $_.Tag.Group -eq 'mine' }).Count | Should Be 0
        }
        It 'a Critical protection setting: the button is there, and accepting it shows the separate warning first' {
            $script:Asked = $null
            Mock Show-ConfirmDialog { $script:Asked = @{ Title = $Title; Confirm = $ConfirmText }; $true }
            $results = @((New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Critical'), (New-Finding 'perf-4-startup' 'perfStartupMany' 'Warning' 'performance'))
            $script:LastScan = [pscustomobject]@{ Context = $null; Results = $results; Profile = 'work'; Mode = 'Quick'; Started = (Get-Date); Finished = (Get-Date) }
            Show-ScanResults -Results $results
            $script:UI.CriticalCount.Text | Should Be '1'
            @(& $buttons 'sec-4-autologon').Count | Should Be 1
            Invoke-AcknowledgeFinding -ResultId 'sec-4-autologon' -On $true
            $script:Asked.Title | Should Be 'Leave this PC without this protection?'
            $script:Asked.Confirm | Should Be 'Yes, it is off on purpose'
            $script:UI.CriticalCount.Text | Should Be '0'
            Get-HealthScore -Results $script:LastScan.Results | Should Be 96      # only the startup warning
            Invoke-AcknowledgeFinding -ResultId 'sec-4-autologon' -On $false
            $script:UI.CriticalCount.Text | Should Be '1'
        }
        It 'a Critical protection setting, warning cancelled: nothing is remembered' {
            Mock Show-ConfirmDialog { $false }
            Remove-Item -LiteralPath $script:Paths.Acknowledged -ErrorAction SilentlyContinue
            $results = @(New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Critical')
            $script:LastScan = [pscustomobject]@{ Context = $null; Results = $results; Profile = 'work'; Mode = 'Quick'; Started = (Get-Date); Finished = (Get-Date) }
            Show-ScanResults -Results $results
            Invoke-AcknowledgeFinding -ResultId 'sec-4-autologon' -On $true
            @(Get-MyAcknowledgements).Count | Should Be 0
            $script:UI.CriticalCount.Text | Should Be '1'
        }
    }
    finally { $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:Paths.Acknowledged = $saved.Path; $script:ResultGroupExpanded = @{} }
}

Describe 'My setting: tied to the machine (MachineGuid), not to the PC name' {
    $saved = $script:Paths.Acknowledged
    $script:Paths.Acknowledged = Join-Path $TestDrive 'ack-machine.json'
    $uac = { New-Finding 'sec-1-uac' 'secUacNoPrompt' }
    try {
        It 'the machine id is this Windows installation''s MachineGuid' {
            $script:MachineIdCache = $null
            $id = Get-MachineId
            $id | Should Match '^(guid:[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}|pc:.+)$'
            $real = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Cryptography' -Name MachineGuid -ErrorAction SilentlyContinue).MachineGuid
            if ($real) { $id | Should Be "guid:$($real.ToLowerInvariant())" }
        }
        It 'kept per MachineGuid: another machine with the SAME PC name does not see it; this one renamed still does' {
            Set-Acknowledgement -Result (& $uac) -On $true -Machine 'guid:aaaaaaaa-1111-2222-3333-444444444444' -Pc 'OFFICE-PC'
            $json = Get-Content -LiteralPath $script:Paths.Acknowledged -Raw
            $json | Should Match 'guid:aaaaaaaa-1111-2222-3333-444444444444'
            $json | Should Not Match '"OFFICE-PC"\s*:'                 # the key is the machine, not the name
            @(Get-MyAcknowledgements -Machine 'guid:bbbbbbbb-1111-2222-3333-444444444444' -Pc 'OFFICE-PC').Count | Should Be 0
            @(Get-MyAcknowledgements -Machine 'guid:aaaaaaaa-1111-2222-3333-444444444444' -Pc 'RENAMED-PC').Count | Should Be 1
            $shown = @(Apply-Acknowledgements -Results @(& $uac) -Records @(Get-MyAcknowledgements -Machine 'guid:aaaaaaaa-1111-2222-3333-444444444444' -Pc 'RENAMED-PC'))
            $shown[0].Severity | Should Be 'Info'
        }
        It 'records of the first version (per PC name) still count on that PC and move to its MachineGuid at the next change' {
            $legacy = '{ "OLD-PC": [ { "id": "sec-1-uac", "key": "secUacNoPrompt", "at": "2026-11-01" } ], "OTHER-PC": [ { "id": "nac-3-profile", "key": "nacNetPublic", "at": "2026-11-01" } ] }'
            [IO.File]::WriteAllText($script:Paths.Acknowledged, $legacy)
            $mine = @(Get-MyAcknowledgements -Machine 'guid:cccccccc-1111-2222-3333-444444444444' -Pc 'OLD-PC')
            $mine.Count | Should Be 1
            $mine[0].sev | Should Be 'Warning'
            Set-Acknowledgement -Result (New-Finding 'perf-4-startup' 'perfStartupMany' 'Warning' 'performance') -On $true -Machine 'guid:cccccccc-1111-2222-3333-444444444444' -Pc 'OLD-PC'
            $all = Read-Acknowledgements
            $all.ContainsKey('OLD-PC') | Should Be $false
            @($all['guid:cccccccc-1111-2222-3333-444444444444'] | ForEach-Object { $_.id } | Sort-Object) -join ',' | Should Be 'perf-4-startup,sec-1-uac'
            $all.ContainsKey('OTHER-PC') | Should Be $true                # another PC's records are left alone
        }
        It 'the level is kept: accepted as Critical stays accepted at Critical; accepted as Warning does not cover a later Critical' {
            Remove-Item -LiteralPath $script:Paths.Acknowledged
            $machine = 'guid:dddddddd-1111-2222-3333-444444444444'
            Set-Acknowledgement -Result (New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Critical') -On $true -Machine $machine -Pc 'PC'
            (@(Get-MyAcknowledgements -Machine $machine -Pc 'PC'))[0].sev | Should Be 'Critical'
            $records = @(Get-MyAcknowledgements -Machine $machine -Pc 'PC')
            (@(Apply-Acknowledgements -Results @(New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Critical') -Records $records))[0].Severity | Should Be 'Info'
            (@(Apply-Acknowledgements -Results @(New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Warning') -Records $records))[0].Severity | Should Be 'Info'
            Set-Acknowledgement -Result (New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Warning') -On $true -Machine $machine -Pc 'PC'
            $records = @(Get-MyAcknowledgements -Machine $machine -Pc 'PC')
            $records.Count | Should Be 1
            $later = @(Apply-Acknowledgements -Results @(New-Finding 'sec-4-autologon' 'secAutoLogonPassword' 'Critical') -Records $records)
            $later[0].Severity | Should Be 'Critical'
        }
        It 'a fault slipped into the file by hand is still not hidden' {
            [IO.File]::WriteAllText($script:Paths.Acknowledged, '{ "guid:eeeeeeee-1111-2222-3333-444444444444": [ { "id": "disk-health-0", "key": "diskHealthBad", "sev": "Critical" }, { "id": "stab-1-bsod", "key": "stabBsod", "sev": "Critical" } ] }')
            $records = @(Get-MyAcknowledgements -Machine 'guid:eeeeeeee-1111-2222-3333-444444444444' -Pc 'PC')
            $records.Count | Should Be 2
            $shown = @(Apply-Acknowledgements -Records $records -Results @((New-Finding 'disk-health-0' 'diskHealthBad' 'Critical' 'disk'), (New-Finding 'stab-1-bsod' 'stabBsod' 'Critical' 'stability')))
            @($shown | ForEach-Object { $_.Severity }) -join ',' | Should Be 'Critical,Critical'
            Get-HealthScore -Results $shown | Should BeLessThan 100
        }
    }
    finally { $script:Paths.Acknowledged = $saved; $script:MachineIdCache = $null }
}

Describe 'My setting: the "Your settings" section (layout)' {
    It 'accepted findings are one section at the END, whatever check they come from; the rest is laid out as before' {
        $accepted = { param($Id, $Key, $CheckId) $r = New-Finding $Id $Key 'Warning' $CheckId; $r | Add-Member Acknowledged $true -Force; $r | Add-Member OriginalSeverity 'Warning' -Force; $r.Severity = 'Info'; $r }
        $results = @(
            (New-Finding 'sec-2-x' 'secUacOff' 'Critical'),
            (New-ScanResult -Id 'stab-1-bsod' -CheckId 'stability' -Severity Warning -TextKey 'stabBsodOnce'),
            (& $accepted 'sec-1-uac' 'secUacNoPrompt' 'security'),
            (New-Finding 'perf-4-startup' 'perfStartupMany' 'Warning' 'performance'),
            (& $accepted 'nac-3-profile' 'nacNetPublic' 'access')
        )
        $layout = @(Get-ResultLayout -Results $results)
        @($layout | ForEach-Object { if ($_.Kind -eq 'group') { "[$($_.Name)]" } else { $_.Result.Id } }) -join ' ' | Should Be 'sec-2-x [stability] perf-4-startup [mine]'
        @($layout[-1].Results | ForEach-Object { $_.Id }) -join ',' | Should Be 'sec-1-uac,nac-3-profile'
    }
    It 'nothing accepted: no such section' {
        @(Get-ResultLayout -Results @(New-Finding 'sec-1-uac' 'secUacNoPrompt') | Where-Object { $_.Kind -eq 'group' }).Count | Should Be 0
    }
}

# The dialog promises "not offered for fixing": the same pattern as OneDrive. "Enable again" is no fix of the finding,
# it takes back what PC Scanner itself switched off, so it stays.
Describe 'My setting: "Many startup programs" - switching off is not offered while it is accepted' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Ack = $script:Paths.Acknowledged; Undo = $script:Paths.StartupChanges; Facts = $script:CheckFacts }
    $script:Paths.Acknowledged = Join-Path $TestDrive 'ack-startup.json'
    $script:Paths.StartupChanges = Join-Path $TestDrive 'startup-changes.json'
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    Update-UiStrings
    Mock Update-BatchButton { }
    Mock Show-ConfirmDialog { $true }
    # a scan with the startup card; -Undo: PC Scanner has switched one program off here
    $scan = {
        param([string]$Key = 'perfStartupMany', [bool]$Undo)
        $records = @()
        if ($Undo) { $records = @([pscustomobject]@{ Pc = $env:COMPUTERNAME; Location = 'HKCU-Run'; Name = 'Old'; Time = '2026-11-20 10:00' }) }
        Save-StartupChanges -Changes $records
        $script:CheckFacts = @{ performance = [pscustomobject]@{ Startup = @([pscustomobject]@{ Name = 'Steam'; Location = 'HKCU-Run'; Enabled = $true; Kind = 'app'; Company = 'Valve' }) } }
        $card = New-Finding 'perf-4-startup' $Key $(if ($Key -eq 'perfStartupMany') { 'Warning' } else { 'OK' }) 'performance'
        $card | Add-Member -NotePropertyName ProducedBy -NotePropertyValue 'performance' -Force
        $script:LastScan = [pscustomobject]@{ Context = $null; Results = @($card); Profile = 'work'; Mode = 'Quick'; Started = (Get-Date); Finished = (Get-Date) }
        Show-ScanResults -Results $script:LastScan.Results
    }
    $accept = { param([bool]$On) Invoke-AcknowledgeFinding -ResultId 'perf-4-startup' -On $On }
    # the startup actions the person really sees: on the card, in Quick tools
    $startupOnly = { param($Children) @($Children | Where-Object { $_.Tag -is [hashtable] -and $_.Tag.FixId -in 'disableStartup', 'enableStartup' } | ForEach-Object { $_.Tag.FixId } | Sort-Object) -join ',' }
    $onCard = { & $startupOnly @(@(Get-ResultCards | Where-Object { $_.Tag.Id -eq 'perf-4-startup' })[0].FindName('FixButtons').Children) }
    $inTools = { & $startupOnly @($script:UI.ToolsList.Children) }
    $fresh = { Remove-Item -LiteralPath $script:Paths.Acknowledged -ErrorAction SilentlyContinue }
    try {
        It 'not accepted: Warning, switching off is on the card and in Quick tools' {
            & $fresh; & $scan
            $script:LastScan.Results[0].Severity | Should Be 'Warning'
            & $onCard | Should Be 'disableStartup'
            & $inTools | Should Be 'disableStartup'
            Get-HealthScore -Results $script:LastScan.Results | Should Be 96
        }
        It 'accepted: Info, no points, and switching off is gone from the card and from Quick tools at once' {
            & $fresh; & $scan
            & $accept $true
            $card = $script:LastScan.Results[0]
            $card.Severity | Should Be 'Info'
            $card.Acknowledged | Should Be $true
            $script:UI.WarningCount.Text | Should Be '0'
            Get-HealthScore -Results $script:LastScan.Results | Should Be 100
            & $onCard | Should Be ''
            & $inTools | Should Be ''
            @(Get-OfferedFixes -Result $card | Where-Object { $_.Id -eq 'disableStartup' }).Count | Should Be 0
            Test-FixAvailable -Fix $script:FixRegistry['disableStartup'] | Should Be $false
        }
        It 'counted as a problem again: Warning, and the button is back in both places at once' {
            & $fresh; & $scan
            & $accept $true
            & $accept $false
            $script:LastScan.Results[0].Severity | Should Be 'Warning'
            $script:UI.WarningCount.Text | Should Be '1'
            Get-HealthScore -Results $script:LastScan.Results | Should Be 96
            & $onCard | Should Be 'disableStartup'
            & $inTools | Should Be 'disableStartup'
        }
        It 'the next scan remembers it: still hidden' {
            & $fresh; & $scan
            & $accept $true
            & $scan
            $script:LastScan.Results[0].Severity | Should Be 'Info'
            & $onCard | Should Be ''
            & $inTools | Should Be ''
        }
        It 'a re-check of the category keeps it hidden' {
            & $fresh; & $scan
            & $accept $true
            $again = New-Finding 'perf-4-startup' 'perfStartupMany' 'Warning' 'performance'
            $again | Add-Member -NotePropertyName ProducedBy -NotePropertyValue 'performance' -Force
            Update-CategoryResults -CheckId 'performance' -Results @($again)
            & $onCard | Should Be ''
            & $inTools | Should Be ''
        }
        It '"Enable again" stays while accepted: what PC Scanner switched off can always be taken back' {
            & $fresh; & $scan -Undo $true
            & $onCard | Should Be 'disableStartup,enableStartup'
            & $accept $true
            & $onCard | Should Be 'enableStartup'
            & $inTools | Should Be 'enableStartup'
            & $accept $false
            & $onCard | Should Be 'disableStartup,enableStartup'
        }
        It 'no longer many (another finding): switching off is offered as on any OK card' {
            & $fresh; & $scan
            & $accept $true
            & $scan -Key 'perfStartupOK'
            $script:LastScan.Results[0].Severity | Should Be 'OK'
            & $onCard | Should Be 'disableStartup'
            & $inTools | Should Be 'disableStartup'
        }
        It 'cancelled in the confirmation: the button stays' {
            & $fresh; & $scan
            Mock Show-ConfirmDialog { $false }
            & $accept $true
            $script:LastScan.Results[0].Severity | Should Be 'Warning'
            & $onCard | Should Be 'disableStartup'
        }
    }
    finally {
        $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:CheckFacts = $saved.Facts
        $script:Paths.Acknowledged = $saved.Ack; $script:Paths.StartupChanges = $saved.Undo
        $script:ResultGroupExpanded = @{}
    }
}

# The whole list, so that the promise cannot break again: a key added to it, or a fix added for one of its keys, is tested
# by being there. Real window, real fix registry; Quick tools with the free AND the pro tier (as licensing will show them).
Describe 'My setting, every key of the list: accepted = not offered for fixing, in buttons and in words' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Ack = $script:Paths.Acknowledged; Undo = $script:Paths.StartupChanges; Facts = $script:CheckFacts; Tiers = $script:QuickToolsTiers }
    $script:Paths.Acknowledged = Join-Path $TestDrive 'ack-all.json'
    $script:Paths.StartupChanges = Join-Path $TestDrive 'startup-all.json'
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    Update-UiStrings
    Mock Update-BatchButton { }
    Mock Show-ConfirmDialog { $true }
    $script:QuickToolsTiers = @('free', 'pro')
    # everything a fix could wait for is there, so only "accepted" can hide it
    Save-StartupChanges -Changes @([pscustomobject]@{ Pc = $env:COMPUTERNAME; Location = 'HKCU-Run'; Name = 'Old'; Time = '2026-11-20 10:00' })
    $script:CheckFacts = @{
        performance = [pscustomobject]@{ Startup = @([pscustomobject]@{ Name = 'Steam'; Location = 'HKCU-Run'; Enabled = $true; Kind = 'app'; Company = 'Valve' }) }
        access      = [pscustomobject]@{ NetProfiles = @([pscustomobject]@{ Category = 'Public'; Alias = 'Wi-Fi'; Index = 9 }) }
        hygiene     = [pscustomobject]@{ Services = [pscustomobject]@{ Stopped = @([pscustomobject]@{ Name = 'TestSvc'; DisplayName = 'Test service' }, [pscustomobject]@{ Name = 'OCButtonService'; DisplayName = 'OCButtonService' }) } }
    }
    $textArgs = @{ winhttpSet = $true; userSet = $true; policy = $false; admin = $true; guest = $true; adminBlock = $false; guestBlock = $false
        camera = $true; microphone = $true }      # audPrivacyBlocked: its privacy pages are offered for what is switched off
    # not a fix of the finding: it takes back what PC Scanner itself switched off
    $undo = @('enableStartup')
    # what could fix this finding: offered for it, or named in its words
    $related = {
        param($Key)
        $words = @(foreach ($field in 'next', 'steps') { $script:Strings["result.$Key.$field"] }) -join ' '
        @($script:FixRegistry.Values | Where-Object { $_.OfferedFor -contains $Key -or $words -match "\{tool:$($_.Id)\}" } | ForEach-Object { $_.Id })
    }
    $ids = { param($Children) @($Children | Where-Object { $_.Tag -is [hashtable] -and $_.Tag.FixId } | ForEach-Object { $_.Tag.FixId }) }
    $theCard = { @(Get-ResultCards | Where-Object { $_.Tag.Id -eq 'the-finding' })[0] }
    try {
        foreach ($key in $script:AcknowledgeableKeys) {
            $levels = if ($script:AcknowledgeableCriticalKeys -contains $key) { 'Critical', 'Warning', 'Info' } else { 'Warning', 'Info' }
            foreach ($level in $levels) {
                It "$key ($level): no action and no advice to press one while accepted, both back afterwards" {
                    Remove-Item -LiteralPath $script:Paths.Acknowledged -ErrorAction SilentlyContinue
                    $fixes = @(& $related $key)
                    $checkId = if ($fixes.Count) { $script:FixRegistry[$fixes[0]].CheckId } else { 'security' }
                    $finding = New-ScanResult -Id 'the-finding' -CheckId $checkId -Severity $level -TextKey $key -TextArgs $textArgs
                    $script:LastScan = [pscustomobject]@{ Context = $null; Results = @($finding); Profile = 'work'; Mode = 'Quick'; Started = (Get-Date); Finished = (Get-Date) }
                    Show-ScanResults -Results $script:LastScan.Results
                    $cardBefore = @(& $ids @((& $theCard).FindName('FixButtons').Children)) -join ','
                    $toolsBefore = @(& $ids @($script:UI.ToolsList.Children) | Where-Object { $fixes -contains $_ }) -join ','
                    $nextBefore = (New-Object Windows.Documents.TextRange -ArgumentList (& $theCard).FindName('HintNextSpan').ContentStart, (& $theCard).FindName('HintNextSpan').ContentEnd).Text
                    $stepsBefore = (& $theCard).FindName('StepsPanel').Children.Count
                    if ($level -ne 'Info' -and $fixes.Count) { $cardBefore | Should Not Be '' }          # the test would see it

                    Invoke-AcknowledgeFinding -ResultId 'the-finding' -On $true
                    $accepted = $script:LastScan.Results[0]
                    $accepted.Severity | Should Be 'Info'
                    Get-HealthScore -Results $script:LastScan.Results | Should Be 100
                    $card = & $theCard
                    @(& $ids @($card.FindName('FixButtons').Children) | Where-Object { $undo -notcontains $_ }) -join ',' | Should Be ''
                    @(& $ids @($script:UI.ToolsList.Children) | Where-Object { $fixes -contains $_ -and $undo -notcontains $_ }) -join ',' | Should Be ''
                    (New-Object Windows.Documents.TextRange -ArgumentList $card.FindName('HintNextSpan').ContentStart, $card.FindName('HintNextSpan').ContentEnd).Text | Should Be (Get-Text -Key 'card.ack.next')
                    $card.FindName('StepsPanel').Children.Count | Should Be 0
                    [string]$card.FindName('StepsSection').Visibility | Should Be 'Collapsed'
                    foreach ($code in 'en', 'uk') {
                        Set-Language -Code $code
                        try {
                            $said = @(foreach ($field in 'title', 'summary', 'whyLine', 'next', 'details', 'why', 'steps') { Get-ResultText -Result $accepted -Field $field }) -join ' '
                            $said | Should Not Match '\bbutton\b|\bbelow"|" below|кнопкою|» нижче'
                            $script:ReportMode = $true
                            $html = New-ReportCard -Result $accepted
                            foreach ($id in $fixes) {
                                $named = Get-Text -Key 'report.toolRef' -Arguments @{ title = "@fixes.$id.title" }
                                $html.Contains((ConvertTo-ReportHtml $named)) | Should Be $false
                            }
                        }
                        finally { $script:ReportMode = $false; Set-Language -Code 'en' }
                    }

                    Invoke-AcknowledgeFinding -ResultId 'the-finding' -On $false
                    $script:LastScan.Results[0].Severity | Should Be $level
                    $card = & $theCard
                    @(& $ids @($card.FindName('FixButtons').Children)) -join ',' | Should Be $cardBefore
                    @(& $ids @($script:UI.ToolsList.Children) | Where-Object { $fixes -contains $_ }) -join ',' | Should Be $toolsBefore
                    (New-Object Windows.Documents.TextRange -ArgumentList $card.FindName('HintNextSpan').ContentStart, $card.FindName('HintNextSpan').ContentEnd).Text | Should Be $nextBefore
                    $card.FindName('StepsPanel').Children.Count | Should Be $stepsBefore
                }
            }
        }
        It 'the shared line, in both languages' {
            Get-Text -Key 'card.ack.next' | Should Be 'Marked as your setting. To fix it, first choose "Count it as a problem again".'
            Set-Language -Code 'uk'
            try { Get-Text -Key 'card.ack.next' | Should Be 'Позначено як ваше налаштування. Щоб виправити, спершу поверніть як проблему.' }
            finally { Set-Language -Code 'en' }
        }
        It 'the firewall is on the list only with another one active' {
            @($script:AcknowledgeableKeys | Where-Object { $_ -like 'secFirewall*' }) -join ',' | Should Be 'secFirewallThirdParty'
            @($script:AcknowledgeableCriticalKeys | Where-Object { $_ -like 'secFirewall*' }).Count | Should Be 0
        }
        It 'the extra warning speaks about the one setting it is left for, the stored password' {
            $script:AcknowledgeableCriticalKeys -join ',' | Should Be 'secAutoLogonPassword'
            Get-Text -Key 'card.ack.criticalText' | Should Not Match 'firewall|antivirus|malware'
            Get-Text -Key 'card.ack.criticalText' | Should Match 'password'
            Set-Language -Code 'uk'
            try { Get-Text -Key 'card.ack.criticalText' | Should Match 'пароль' } finally { Set-Language -Code 'en' }
        }
        It 'Defender switched off is not on the list: only another active antivirus lifts its penalty' {
            $script:AcknowledgeableKeys -contains 'defRealtimeOff' | Should Be $false
            $script:AcknowledgeableCriticalKeys -contains 'defRealtimeOff' | Should Be $false
        }
    }
    finally {
        $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:CheckFacts = $saved.Facts; $script:QuickToolsTiers = $saved.Tiers
        $script:Paths.Acknowledged = $saved.Ack; $script:Paths.StartupChanges = $saved.Undo
        $script:ResultGroupExpanded = @{}
    }
}
