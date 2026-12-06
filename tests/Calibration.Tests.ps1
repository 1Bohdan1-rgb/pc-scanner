. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Stability.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Hygiene.Collect.ps1')

# 1.2 calibration (user feedback):
#   1  a vendor overclocking utility's service that is automatic but stopped = Info, no points, action = startup to Manual
#   2  the Full scan is what runs; Quick is an option in settings.json
# Nothing on this PC is changed: every service call is mocked.

$script:VendorNoteUk = 'Вендорська OC/утиліта (напр. Gigabyte EasyTune), зазвичай нешкідлива — вмикайте лише якщо користуєтесь цією функцією'
$script:VendorActionUk = 'Перевести автозапуск у Manual (прибирає попередження)'

function New-Stopped { param([string]$Name, [int]$ExitCode = 0, [string]$Display = $Name) [pscustomobject]@{ Name = $Name; DisplayName = $Display; ExitCode = $ExitCode } }
function New-CalFacts {
    param([object[]]$Stopped = @())
    [pscustomobject]@{
        Services     = [pscustomobject]@{ Stopped = $Stopped; NormalCount = 3 }
        GroupPolicy  = [pscustomobject]@{ PartOfDomain = $false; Days = 7; Count = 0; Newest = $null; Ids = @() }
        Mdm          = [pscustomobject]@{ EntraJoined = $false; MdmUrlSet = $false }
        Certificates = [pscustomobject]@{ Total = 0; Expiring = 0; Expired = 0; SoonestDays = $null }
        Errors       = @{}
    }
}
function Get-ServiceCards { param($Facts) @(ConvertTo-HygieneResults -Facts $Facts | Where-Object { $_.Id -like 'hyg-1-*' }) }

Describe 'Vendor OC utility: the allowlist and its texts are in the config, with reasons' {
    $original = $script:Paths.Thresholds
    $json = Get-Content -LiteralPath $original -Raw -Encoding UTF8 | ConvertFrom-Json
    $bad = Join-Path $TestDrive 'thresholds.json'
    Mock Write-Log { }
    try {
        It 'small: the first and only entry is OCButtonService = Gigabyte EasyTune, with a reason' {
            $entries = @($json.vendorUtilities.services.PSObject.Properties)
            $entries.Count | Should Be 1
            $entries[0].Name | Should Be 'OCButtonService'
            $entries[0].Value.name | Should Be 'Gigabyte EasyTune'
            $entries[0].Value.description | Should Not BeNullOrEmpty
            $entries[0].Value.source | Should Not BeNullOrEmpty
        }
        It 'both texts are there in both languages, with a reason, and they are the requested ones' {
            foreach ($name in 'note', 'action') {
                foreach ($field in 'en', 'uk', 'description', 'source') { $json.vendorUtilities.texts.$name.$field | Should Not BeNullOrEmpty }
            }
            $json.vendorUtilities.texts.note.uk | Should Be $script:VendorNoteUk
            $json.vendorUtilities.texts.action.uk | Should Be $script:VendorActionUk
        }
        It 'the built-in copy is the same, so a broken file changes nothing' {
            foreach ($code in 'en', 'uk') {
                $lang = Get-Content -LiteralPath (Join-Path $script:RepoRoot "src\lang\$code.json") -Raw -Encoding UTF8 | ConvertFrom-Json
                $lang.result.hygVendorUtility.whyLine | Should Be $json.vendorUtilities.texts.note.$code
                $lang.result.hygVendorUtility.why | Should Be $json.vendorUtilities.texts.note.$code
                $lang.fixes.vendorServiceManual.title | Should Be $json.vendorUtilities.texts.action.$code
            }
            @($script:VendorUtilityDefaults.Keys) -join ',' | Should Be 'OCButtonService'
            $script:VendorUtilityDefaults['OCButtonService'] | Should Be 'Gigabyte EasyTune'
        }
        It 'configurable: another entry and another text take effect without a code change' {
            [IO.File]::WriteAllText($bad, '{ "vendorUtilities": { "services": { "ContosoOC": { "name": "Contoso Tuner" } }, "texts": { "note": { "en": "Own note" }, "action": { "en": "Own action" } } } }')
            $script:Paths.Thresholds = $bad
            Import-Thresholds
            Set-Language -Code 'en'
            $cards = @(Get-ServiceCards (New-CalFacts @((New-Stopped 'ContosoOC'))))
            $cards[0].TextKey | Should Be 'hygVendorUtility'
            Get-ResultText $cards[0] 'whyLine' | Should Be 'Own note'
            Get-ResultText $cards[0] 'summary' | Should Match 'Contoso Tuner'
            Get-Text -Key 'fixes.vendorServiceManual.title' | Should Be 'Own action'
            # the list in the file is the list: the built-in one is not added to it
            @(Get-ServiceCards (New-CalFacts @((New-Stopped 'OCButtonService'))))[0].TextKey | Should Be 'hygServicesStopped'
        }
        It 'an empty list switches the calibration off' {
            [IO.File]::WriteAllText($bad, '{ "vendorUtilities": { "services": { } } }')
            $script:Paths.Thresholds = $bad
            Import-Thresholds
            @(Get-ServiceCards (New-CalFacts @((New-Stopped 'OCButtonService'))))[0].Severity | Should Be 'Warning'
        }
        It 'no wildcards: a name that is not a plain service name is ignored, and logged' {
            [IO.File]::WriteAllText($bad, '{ "vendorUtilities": { "services": { "*": { "name": "x" }, "Win.*|VPN": { "name": "y" } } } }')
            $script:Paths.Thresholds = $bad
            Import-Thresholds
            @(Get-ServiceCards (New-CalFacts @((New-Stopped 'VpnAgent'))))[0].Severity | Should Be 'Warning'
            Assert-MockCalled Write-Log -Scope It -ParameterFilter { $Message -match 'vendorUtilities' }
        }
        foreach ($case in @(@{ Name = 'a broken file'; Text = '{ broken' }, @{ Name = 'no section'; Text = '{ }' }, @{ Name = 'a section that is not a list'; Text = '{ "vendorUtilities": { "services": "OCButtonService" } }' })) {
            It "$($case.Name): the built-in list and texts" {
                [IO.File]::WriteAllText($bad, $case.Text)
                $script:Paths.Thresholds = $bad
                Import-Thresholds
                Set-Language -Code 'uk'
                try {
                    $card = @(Get-ServiceCards (New-CalFacts @((New-Stopped 'OCButtonService'))))[0]
                    $card.TextKey | Should Be 'hygVendorUtility'
                    Get-ResultText $card 'whyLine' | Should Be $script:VendorNoteUk
                }
                finally { Set-Language -Code 'en' }
            }
        }
    }
    finally {
        $script:Paths.Thresholds = $original
        Import-Thresholds
        Set-Language -Code 'en'
    }
}

Describe 'Vendor OC utility stopped: Info, no points, not hidden' {
    $saved = $script:Profile
    try {
        foreach ($pcProfile in 'home', 'work') {
            foreach ($exit in 0, 1053, 1067, 1077) {
                It "$pcProfile PC, exit code $exit (stopped / does not start): one Info card, 0 points" {
                    $script:Profile = $pcProfile
                    $cards = @(Get-ServiceCards (New-CalFacts @((New-Stopped 'OCButtonService' $exit))))
                    $cards.Count | Should Be 1
                    $cards[0].Id | Should Be 'hyg-1-vendor'
                    $cards[0].Severity | Should Be 'Info'
                    Get-HealthScore -Results $cards | Should Be 100
                    $summary = Get-ResultText $cards[0] 'summary'
                    $summary | Should Match 'Gigabyte EasyTune'
                    $summary | Should Match 'OCButtonService'
                    if ($exit) { $summary | Should Match "exit $exit" }
                }
            }
        }
        $script:Profile = 'work'
        It 'from what Windows reports (Win32_Service: automatic, stopped) to the card' {
            Mock Get-CimInstance { [pscustomobject]@{ Name = 'OCButtonService'; DisplayName = 'OCButtonService'; DelayedAutoStart = $false; ExitCode = 1053 } } -ParameterFilter { $ClassName -eq 'Win32_Service' }
            Mock Test-Path { $false } -ParameterFilter { "$LiteralPath" -like '*TriggerInfo' }
            $facts = New-CalFacts
            $facts.Services = Get-StoppedServiceFacts
            @(Get-ServiceCards $facts)[0].Severity | Should Be 'Info'
        }
        It 'the requested words, in Ukrainian: the note, and Manual as the next step - not "start it"' {
            $card = @(Get-ServiceCards (New-CalFacts @((New-Stopped 'OCButtonService'))))[0]
            Set-Language -Code 'uk'
            try {
                Get-ResultText $card 'whyLine' | Should Be $script:VendorNoteUk
                Get-ResultText $card 'why' | Should Be $script:VendorNoteUk
                $next = Get-ResultText $card 'next'
                $next.Contains($script:VendorActionUk) | Should Be $true
                $next.Contains((Get-Text -Key 'fixes.startAutoService.title')) | Should Be $false
                (@(Get-ResultText $card 'steps') -join ' ').Contains((Get-Text -Key 'fixes.startAutoService.title')) | Should Be $false
            }
            finally { Set-Language -Code 'en' }
        }
        It 'the service name in any case is the same service' {
            @(Get-ServiceCards (New-CalFacts @((New-Stopped 'ocbuttonservice'))))[0].Severity | Should Be 'Info'
        }
        foreach ($name in 'OCButtonService2', 'MyOCButtonService', 'EasyTuneEngineService', 'VpnAgent') {
            It "only the exact names on the list: $name is still a Warning" {
                $cards = @(Get-ServiceCards (New-CalFacts @((New-Stopped $name))))
                $cards[0].Severity | Should Be 'Warning'
                Get-HealthScore -Results $cards | Should Be 96
            }
        }
        It 'a display name cannot borrow the calibration' {
            @(Get-ServiceCards (New-CalFacts @((New-Stopped 'VpnAgent' -Display 'OCButtonService'))))[0].Severity | Should Be 'Warning'
        }
        It 'next to a real stopped service: that one keeps its Warning and is counted alone' {
            $cards = @(Get-ServiceCards (New-CalFacts @((New-Stopped 'OCButtonService'), (New-Stopped 'VpnAgent' 1067 'VPN Agent'))))
            $cards.Count | Should Be 2
            $other = Get-Card $cards 'hyg-1-services'
            $other.Severity | Should Be 'Warning'
            $other.TextArgs.count | Should Be 1
            $other.TextArgs.list | Should Not Match 'OCButton'
            @($other.Evidence).Count | Should Be 1
            (Get-Card $cards 'hyg-1-vendor').Severity | Should Be 'Info'
            Get-HealthScore -Results $cards | Should Be 96
        }
        It 'never "all automatic services are running" while it is stopped' {
            @(Get-ServiceCards (New-CalFacts @((New-Stopped 'OCButtonService'))) | Where-Object { $_.TextKey -eq 'hygServicesOK' }).Count | Should Be 0
        }
    }
    finally { $script:Profile = $saved }
}

Describe 'Vendor OC utility: the action is Manual, not start; and it can be "my setting"' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Ack = $script:Paths.Acknowledged; Facts = $script:CheckFacts; Tiers = $script:QuickToolsTiers }
    $script:Paths.Acknowledged = Join-Path $TestDrive 'ack-vendor.json'
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    Update-UiStrings
    Mock Update-BatchButton { }
    Mock Show-ConfirmDialog { $true }
    $show = {
        param([object[]]$Stopped)
        Remove-Item -LiteralPath $script:Paths.Acknowledged -ErrorAction SilentlyContinue
        $facts = New-CalFacts $Stopped
        $script:CheckFacts = @{ hygiene = $facts }
        $script:LastScan = [pscustomobject]@{ Context = $null; Results = @(Get-ServiceCards $facts); Profile = 'work'; Mode = 'Full'; Started = (Get-Date); Finished = (Get-Date) }
        Show-ScanResults -Results $script:LastScan.Results
    }
    $onCard = {
        param([string]$Id)
        $card = @(Get-ResultCards | Where-Object { $_.Tag.Id -eq $Id })[0]
        @($card.FindName('FixButtons').Children | Where-Object { $_.Tag -is [hashtable] -and $_.Tag.FixId } | ForEach-Object { $_.Tag.FixId }) -join ','
    }
    try {
        It 'its card offers exactly one action, Manual; "start" is not offered anywhere' {
            & $show @((New-Stopped 'OCButtonService' 1053))
            & $onCard 'hyg-1-vendor' | Should Be 'vendorServiceManual'
            Test-FixAvailable -Fix $script:FixRegistry['startAutoService'] | Should Be $false
            Test-FixAvailable -Fix $script:FixRegistry['vendorServiceManual'] | Should Be $true
            $plan = Get-FixPlan -Results $script:LastScan.Results
            @($plan.Safe).Count + @($plan.Decide).Count | Should Be 0          # Info: no "fix all", no decision asked
        }
        It 'the recommended action is ticked; the logged command says what changes' {
            & $show @((New-Stopped 'OCButtonService'))
            $fix = $script:FixRegistry['vendorServiceManual']
            $choices = @(& $fix.DynamicItems)
            $choices.Count | Should Be 1
            $choices[0].IsChecked | Should Be $true
            $steps = @(& $fix.StepsForItems @('OCButtonService'))
            $steps.Count | Should Be 1
            $steps[0].Action | Should Be 'Set-VendorServiceManual'
            Get-FixCommandText -Steps $steps | Should Be "Set-VendorServiceManual -Name 'OCButtonService'"
        }
        It 'with a real stopped service: each card its own action, neither takes the other''s service' {
            & $show @((New-Stopped 'OCButtonService'), (New-Stopped 'VpnAgent'))
            & $onCard 'hyg-1-services' | Should Be 'startAutoService'
            & $onCard 'hyg-1-vendor' | Should Be 'vendorServiceManual'
            @(& $script:FixRegistry['startAutoService'].DynamicItems | ForEach-Object { $_.Value }) -join ',' | Should Be 'VpnAgent'
            @(& $script:FixRegistry['vendorServiceManual'].DynamicItems | ForEach-Object { $_.Value }) -join ',' | Should Be 'OCButtonService'
            @(& $script:FixRegistry['startAutoService'].StepsForItems @('OCButtonService')).Count | Should Be 0
            @(& $script:FixRegistry['vendorServiceManual'].StepsForItems @('VpnAgent', 'WinDefend')).Count | Should Be 0
        }
        It '"my setting": neutral, no points, no action, the shared line - and back' {
            & $show @((New-Stopped 'OCButtonService'))
            Test-CanAcknowledge -Result $script:LastScan.Results[0] | Should Be $true
            Invoke-AcknowledgeFinding -ResultId 'hyg-1-vendor' -On $true
            $card = $script:LastScan.Results[0]
            $card.Acknowledged | Should Be $true
            $card.Severity | Should Be 'Info'
            Get-HealthScore -Results $script:LastScan.Results | Should Be 100
            & $onCard 'hyg-1-vendor' | Should Be ''
            Test-FixAvailable -Fix $script:FixRegistry['vendorServiceManual'] | Should Be $false
            Get-ResultText $card 'next' | Should Be (Get-Text -Key 'card.ack.next')
            @(Apply-Acknowledgements -Results @(Get-ServiceCards (New-CalFacts @((New-Stopped 'OCButtonService')))))[0].Acknowledged | Should Be $true
            Invoke-AcknowledgeFinding -ResultId 'hyg-1-vendor' -On $false
            $script:LastScan.Results[0].Severity | Should Be 'Info'
            & $onCard 'hyg-1-vendor' | Should Be 'vendorServiceManual'
        }
        It 'in "Show stopped services" it is listed, as a vendor utility and not as something to look at' {
            Get-DetailsKind -Result (New-ScanResult -CheckId hygiene -Severity Info -TextKey 'hygVendorUtility') | Should Be 'services'
            $ui = @{ RowsPanel = (New-Object Windows.Controls.StackPanel); SummaryText = (New-Object Windows.Controls.TextBlock); NotesText = (New-Object Windows.Controls.TextBlock); MessageText = (New-Object Windows.Controls.TextBlock) }
            $data = [pscustomobject]@{ Services = @([pscustomobject]@{ Name = 'OCButtonService'; DisplayName = 'OCButtonService'; StartType = 'auto'; Normal = $false }) }
            Mock New-DetailsRow { $global:CalBadge = $Badges[0]; New-Object Windows.Controls.Border }
            Update-ServiceDetails -Ui $ui -Data $data
            try {
                $ui.RowsPanel.Children.Count | Should Be 1
                $global:CalBadge.Key | Should Be 'details.services.vendor'
                $global:CalBadge.Brush | Should Be 'Info'
                $ui.SummaryText.Text | Should Match '^0 '
                $ui.NotesText.Text | Should Not Match 'to start a service'
            }
            finally { Remove-Variable -Name CalBadge -Scope Global -ErrorAction SilentlyContinue }
        }
    }
    finally {
        $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:CheckFacts = $saved.Facts
        $script:Paths.Acknowledged = $saved.Ack; $script:ResultGroupExpanded = @{}
    }
}

Describe 'Vendor OC utility: what "Manual" does, and only that' {
    $savedView = $script:ViewOnlyMode
    $script:ViewOnlyMode = $false
    Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_Service' } {
        $global:CalFilter = $Filter
        if ($global:CalService) { $global:CalService.PSObject.Copy() }
    }
    # Invoke-CimMethod takes a real CimInstance: the seam in front of it gets the fake service
    Mock Invoke-ServiceManualMethod {
        [void]$global:CalCalls.Add('ChangeStartMode Manual')
        if ($global:CalAnswer -eq 0 -and -not $global:CalIgnored) { $global:CalService.StartMode = 'Manual' }
        $global:CalAnswer
    }
    Mock Invoke-ServiceStartMethod { [void]$global:CalCalls.Add('StartService'); 0 }
    $reset = {
        param([string]$Mode = 'Auto', [string]$State = 'Stopped', [int]$Answer = 0, [bool]$Ignored)
        $global:CalService = [pscustomobject]@{ Name = 'OCButtonService'; StartMode = $Mode; State = $State }
        $global:CalAnswer = $Answer; $global:CalIgnored = $Ignored; $global:CalFilter = ''
        $global:CalCalls = New-Object Collections.ArrayList
    }
    try {
        It 'automatic and stopped: startup becomes Manual, and it is not started' {
            & $reset
            Set-VendorServiceManual -Name 'OCButtonService' | Should Match 'Manual'
            $global:CalCalls -join ',' | Should Be 'ChangeStartMode Manual'
            $global:CalService.StartMode | Should Be 'Manual'
            $global:CalService.State | Should Be 'Stopped'
        }
        It 'already Manual: nothing to do' {
            & $reset -Mode 'Manual'
            Set-VendorServiceManual -Name 'OCButtonService' | Should Match 'already'
            $global:CalCalls.Count | Should Be 0
        }
        It 'Disabled is never turned into Manual (that would be switching it on)' {
            & $reset -Mode 'Disabled'
            { Set-VendorServiceManual -Name 'OCButtonService' } | Should Throw 'no longer'
            $global:CalCalls.Count | Should Be 0
        }
        It 'running by now (somebody uses it): not changed' {
            & $reset -State 'Running'
            { Set-VendorServiceManual -Name 'OCButtonService' } | Should Throw 'is running'
            $global:CalCalls.Count | Should Be 0
        }
        It 'Windows refuses: an error with its answer' {
            & $reset -Answer 2
            { Set-VendorServiceManual -Name 'OCButtonService' } | Should Throw 'answered 2'
        }
        It 'answered OK but still automatic: not a success' {
            & $reset -Ignored $true
            { Set-VendorServiceManual -Name 'OCButtonService' } | Should Throw 'still'
        }
        It 'a name with a quote or backslash is escaped' {
            & $reset
            $global:CalService = $null
            { Set-VendorServiceManual -Name "a'b\c" } | Should Throw 'not found'
            $global:CalFilter | Should Be "Name='a\'b\\c'"
        }
        It 'view-only: refused' {
            & $reset
            $script:ViewOnlyMode = $true
            try { { Set-VendorServiceManual -Name 'OCButtonService' } | Should Throw 'View-only' }
            finally { $script:ViewOnlyMode = $false }
            $global:CalCalls.Count | Should Be 0
        }
        It 'the real call is ChangeStartMode to Manual, a value Windows accepts' {
            $code = (Get-Content -LiteralPath $script:Paths.FixRunner -Raw -Encoding UTF8)
            $code | Should Match "ChangeStartMode -Arguments @\{ StartMode = 'Manual' \}"
            $method = (Get-CimClass -ClassName Win32_Service).CimClassMethods['ChangeStartMode']
            @($method.Parameters['StartMode'].Qualifiers | Where-Object { $_.Name -eq 'ValueMap' } | ForEach-Object { $_.Value }) -contains 'Manual' | Should Be $true
        }
        It 'allowlisted, never "stopped" without proof, never a block, never in "Fix all safe issues"' {
            $AllowedActions -contains 'Set-VendorServiceManual' | Should Be $true
            Test-StopConfirmable -Kind Action -Name 'Set-VendorServiceManual' | Should Be $false
            Test-StepBlocks -Kind Action -Name 'Set-VendorServiceManual' | Should Be $false
            $fix = $script:FixRegistry['vendorServiceManual']
            $copy = $fix.PSObject.Copy(); $copy.BatchSafe = $true
            Test-FixBatchSafe -Fix $copy | Should Be $false
        }
    }
    finally {
        $script:ViewOnlyMode = $savedView
        Remove-Variable -Name CalService, CalAnswer, CalIgnored, CalFilter, CalCalls -Scope Global -ErrorAction SilentlyContinue
    }
}

Describe 'Vendor OC utility: the result after the fix is the true one' {
    $saved = @{ Facts = $script:CheckFacts; Last = $script:LastScan; History = $script:FixHistory; Outcomes = $script:FixOutcomes }
    Mock Set-SystemHeader { }
    Mock Get-SystemInfo { [pscustomobject]@{} }
    Mock Update-CategoryResults { }
    Mock Set-ToolsResult { }
    Mock Show-FixFailure { }
    Mock Show-ConfirmDialog { $true }
    Mock Save-FixOutput { }
    Mock Get-ResultCards { }
    Mock Write-ActionLog { }
    Mock Set-FixCompare { }
    Mock Complete-FixFlow { $global:CalOutcome = $OutcomeKey }
    try {
        foreach ($case in @(@{ Name = 'now Manual'; After = @(); Expect = 'fixed' }, @{ Name = 'still automatic'; After = @((New-Stopped 'OCButtonService')); Expect = 'still' })) {
            It "$($case.Name): $($case.Expect)" {
                $script:FixHistory = New-Object System.Collections.Generic.List[object]
                $script:FixOutcomes = @{}; $script:CheckFacts = @{}; $global:CalOutcome = ''
                $script:LastScan = [pscustomobject]@{ Results = @(Get-ServiceCards (New-CalFacts @((New-Stopped 'OCButtonService')))) }
                $run = [pscustomobject]@{ Success = $true; Steps = @([pscustomobject]@{ Command = 'x'; ExitCode = 0; Error = $null; TimedOut = $false; Output = 'ok'; Skipped = $false }) }
                Complete-FixRecheck -Output (New-CalFacts $case.After) -Context @{ Fix = $script:FixRegistry['vendorServiceManual']; ResultId = 'hyg-1-vendor'; Run = $run; Started = (Get-Date); Command = 'x' }
                $global:CalOutcome | Should Be $case.Expect
            }
        }
    }
    finally {
        $script:CheckFacts = $saved.Facts; $script:LastScan = $saved.Last; $script:FixHistory = $saved.History; $script:FixOutcomes = $saved.Outcomes
        Remove-Variable -Name CalOutcome -Scope Global -ErrorAction SilentlyContinue
    }
}

Describe 'One scan: no scan type to choose' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Extra = $script:SettingsExtra; File = $script:Paths.Settings; State = $script:ScanState; Timer = $script:ScanTimer; Last = $script:LastScan; Scanning = $script:IsScanning; Transport = $script:ScanTransport }
    $script:Paths.Settings = Join-Path $TestDrive 'settings.json'
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Update-UiStrings
    Mock Write-Log { }
    Mock Reset-ScanCache { }
    Mock Set-ScanUiState { }
    Mock Clear-ScanResults { }
    Mock Set-ScanStatus { }
    Mock Set-ToolsResult { }
    Mock Hide-FixCompare { }
    Mock Update-BatchResult { }
    Mock Assert-OperatorAuthorized { $true }
    Mock Assert-TargetConsent { }
    Mock Get-ScanTransport {
        $source = [string]$global:CalSource
        [pscustomobject]@{ Source = $source; Open = { [pscustomobject]@{ Source = [string]$global:CalSource; TargetHost = 'TEST-PC' } }; Close = { } }
    }
    # settings.json as it is on a PC -> what "Scan" then runs
    $scan = {
        param([string]$Json, [string]$Source = 'Local')
        Remove-Item -LiteralPath $script:Paths.Settings -ErrorAction SilentlyContinue
        if ($Json) { [IO.File]::WriteAllText($script:Paths.Settings, $Json) }
        $script:SettingsExtra = (Get-Settings).extra
        $global:CalSource = $Source
        $script:IsScanning = $false; $script:ScanState = $null
        $script:ScanTimer = New-Object Windows.Threading.DispatcherTimer
        $script:ScanTimer.Interval = [TimeSpan]::FromHours(1)
        $script:UI.PermissionCheck.IsChecked = $true
        try { Start-Scan } finally { $script:ScanTimer.Stop() }
        $script:ScanState
    }
    # 1.2: ONE scan - whatever an old settings.json still says about "scanMode", nothing to choose any more
    $cases = @(
        @{ Name = 'a new installation, no settings';      Json = '' }
        @{ Name = 'settings from 1.1 (no scan type)';     Json = '{ "language": "en", "profile": "home" }' }
        @{ Name = 'an old "scanMode": "quick" is ignored'; Json = '{ "scanMode": "quick" }' }
        @{ Name = 'an old "scanMode": "full"';            Json = '{ "scanMode": "full" }' }
        @{ Name = 'a broken settings file';               Json = '{ broken' }
    )
    try {
        foreach ($case in $cases) {
            It "$($case.Name): the one scan runs - with the component store, without the driver updates" {
                $state = & $scan $case.Json
                $state.Mode | Should Be 'Full'
                $ids = @($state.Checks | ForEach-Object { $_.Id })
                $ids.Count | Should Be @(Get-ScanChecks -Mode Full).Count
                $ids -contains 'integrity' | Should Be $true
                $ids -contains 'driverupdates' | Should Be $false          # (a) a step of its own after the scan
            }
        }
        It 'a scan of another PC over WinRM is the same one scan' {
            (& $scan '' 'Remote').Mode | Should Be 'Full'
        }
        It 'an agent runs its own (shorter) list: no grey "not run" card on every one of its scans' {
            $state = & $scan '' 'Agent'
            $state.Mode | Should Be 'Quick'
            @($state.Checks | ForEach-Object { $_.Id }) -contains 'integrity' | Should Be $false
            @($state.Checks | ForEach-Object { $_.Id }) -contains 'driverupdates' | Should Be $false
        }
        It 'no scan type in the window at all: no radio buttons, no type caption, one hint that follows the language' {
            foreach ($name in 'QuickRadio', 'FullRadio', 'ModeName', 'ModeTime', 'ModeHint') { $script:UI.ContainsKey($name) | Should Be $false }
            $xaml = Get-Content -LiteralPath $script:Paths.MainXaml -Raw -Encoding UTF8
            $xaml | Should Not Match 'scan\.type'
            Update-ScanHint
            $script:UI.ScanHint.Text | Should Match '^One scan, about 30 s'
            $script:UI.ScanHint.Text | Should Match 'Driver updates are a separate step'
            $script:UI.ScanHint.Text | Should Not Match 'settings\.json|Quick|Full'
            Set-Language -Code 'uk'
            try { Update-ScanHint; $script:UI.ScanHint.Text | Should Match '^Одна перевірка' } finally { Set-Language -Code 'en' }
        }
        It 'the texts of the old choice are gone from both languages' {
            foreach ($key in 'scan.type', 'scan.quick', 'scan.quickTime', 'scan.full', 'scan.fullTime', 'scan.hintQuick', 'scan.hintFull') {
                Get-Text -Key $key -Optional | Should Be $null
            }
        }
        It 'nobody is asked to choose Quick or Full any more' {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try { Get-Text -Key 'list.noResultsText' | Should Not Match 'Quick|швидку' } finally { Set-Language -Code 'en' }
            }
        }
    }
    finally {
        $script:UI = $saved.UI; $script:SettingsExtra = $saved.Extra; $script:Paths.Settings = $saved.File
        $script:ScanState = $saved.State; $script:ScanTimer = $saved.Timer; $script:LastScan = $saved.Last; $script:IsScanning = $saved.Scanning; $script:ScanTransport = $saved.Transport
        Remove-Variable -Name CalSource -Scope Global -ErrorAction SilentlyContinue
    }
}
