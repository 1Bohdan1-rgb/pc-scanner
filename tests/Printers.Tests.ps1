. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')      # runner functions (nothing runs on load)
. (Join-Path $script:RepoRoot 'src\checks\Printers.Collect.ps1')   # Test-VirtualPrinter (only defines functions)

function New-Printer { param($Name, $Status = 'Normal', [switch]$Default, [switch]$Offline, [switch]$Virtual)
    [pscustomobject]@{ Name = $Name; Status = $Status; Offline = [bool]$Offline; IsDefault = [bool]$Default; IsVirtual = [bool]$Virtual } }
function New-PrinterFacts {
    param([object[]]$Printers = @(), [string]$Status = 'Running', [string]$StartType = 'Automatic', [object[]]$Jobs = @())
    [pscustomobject]@{ Service = [pscustomobject]@{ Status = $Status; StartType = $StartType }; ServiceError = $null
        Printers = $Printers; PrintersError = $null; FromRegistry = $false; Jobs = $Jobs; JobsError = $null; Now = $script:FixedNow }
}
$builtIn = @((New-Printer 'Microsoft Print to PDF' -Default -Virtual), (New-Printer 'OneNote (Desktop)' -Virtual), (New-Printer 'Fax' -Virtual))
$office = New-Printer 'Office LaserJet' -Default
function Get-Prn { param($Facts, $Id) Get-Card (ConvertTo-PrinterResults -Facts $Facts) $Id }

Describe 'Printers: built-in software printers are not printers' {
    It 'Print to PDF / XPS / OneNote / Fax are recognised (port or driver)' {
        Test-VirtualPrinter -PortName 'PORTPROMPT:' -DriverName 'Microsoft Print To PDF' | Should Be $true
        Test-VirtualPrinter -PortName 'nul:' -DriverName 'Send to Microsoft OneNote 16 Driver' | Should Be $true
        Test-VirtualPrinter -PortName 'SHRFAX:' -DriverName 'Microsoft Shared Fax Driver' | Should Be $true
        Test-VirtualPrinter -PortName 'IP_192.168.1.50' -DriverName 'HP Universal Printing PCL 6' | Should Be $false
        Test-VirtualPrinter -PortName 'USB001' -DriverName 'Canon G3010 series' | Should Be $false
    }
    It 'only built-in ones (like this PC) = OK "No printers", naming the built-in ones' {
        $card = Get-Prn (New-PrinterFacts -Printers $builtIn) 'prn-2-printers'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'title' | Should Be 'No printers'
        Get-ResultText $card 'details' | Should Match 'Microsoft Print to PDF'
    }
    It 'nothing installed at all = OK "No printers"' { (Get-Prn (New-PrinterFacts) 'prn-2-printers').TextKey | Should Be 'prnNone' }
}

Describe 'Printers: Print Spooler' {
    $cases = @(
        @{ Name = 'running = OK';                                   Printers = @($office);  Status = 'Running'; Start = 'Automatic'; Expected = 'OK' }
        @{ Name = 'stopped with a real printer = Critical';         Printers = @($office);  Status = 'Stopped'; Start = 'Automatic'; Expected = 'Critical' }
        @{ Name = 'disabled with a real printer = Warning (often on purpose), not Critical'; Printers = @($office); Status = 'Stopped'; Start = 'Disabled'; Expected = 'Warning' }
        @{ Name = 'disabled, only built-in printers = Warning';     Printers = $builtIn;    Status = 'Stopped'; Start = 'Disabled';  Expected = 'Warning' }
        @{ Name = 'stopped although set to Manual, real printer = Critical (does not run)'; Printers = @($office); Status = 'Stopped'; Start = 'Manual'; Expected = 'Critical' }
        @{ Name = 'stopped, only built-in printers = Warning (no PDF)'; Printers = $builtIn; Status = 'Stopped'; Start = 'Manual'; Expected = 'Warning' }
        @{ Name = 'disabled and no printers at all = OK (on purpose)'; Printers = @();       Status = 'Stopped'; Start = 'Disabled';  Expected = 'OK' }
    )
    foreach ($c in $cases) {
        It $c.Name { (Get-Prn (New-PrinterFacts -Printers $c.Printers -Status $c.Status -StartType $c.Start) 'prn-1-spooler').Severity | Should Be $c.Expected }
    }
    It 'disabled on purpose: the card says it may be a security choice, in both languages' {
        $card = Get-Prn (New-PrinterFacts -Printers @($office) -Status 'Stopped' -StartType 'Disabled') 'prn-1-spooler'
        $card.TextKey | Should Be 'prnSpoolerDisabled'
        Get-ResultText $card 'whyLine' | Should Match 'PrintNightmare\). If you do not print, all is well'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'whyLine' | Should Match 'Якщо ви не друкуєте — усе гаразд' } finally { Set-Language -Code 'en' }
    }
    It 'disabled on purpose can be accepted as "my setting" (no extra warning: it is not Critical)' {
        $card = Get-Prn (New-PrinterFacts -Printers @($office) -Status 'Stopped' -StartType 'Disabled') 'prn-1-spooler'
        $card.Source = 'Live'
        Test-CanAcknowledge -Result $card | Should Be $true
        Test-AcknowledgeNeedsWarning -Result $card | Should Be $false
    }
    It 'really broken spooler (set to start automatically, but not running): Critical, cannot be accepted' {
        $card = Get-Prn (New-PrinterFacts -Printers @($office) -Status 'Stopped' -StartType 'Automatic') 'prn-1-spooler'
        $card.Severity | Should Be 'Critical'
        $card.TextKey | Should Be 'prnSpoolerStopped'
        $card.Source = 'Live'
        Test-CanAcknowledge -Result $card | Should Be $false
        (@(Get-OfferedFixes -Result $card | ForEach-Object Id)) -contains 'startSpooler' | Should Be $true
    }
    It 'a disabled spooler is never offered "Start" (it cannot start while disabled)' {
        $card = Get-Prn (New-PrinterFacts -Printers $builtIn -Status 'Stopped' -StartType 'Disabled') 'prn-1-spooler'
        $card.TextKey | Should Be 'prnSpoolerDisabled'
        $card.Source = 'Live'
        (@(Get-OfferedFixes -Result $card | ForEach-Object Id)) -contains 'startSpooler' | Should Be $false
    }
    It 'stopped spooler = no job card (Windows cannot list jobs then)' {
        Get-Prn (New-PrinterFacts -Printers @($office) -Status 'Stopped') 'prn-3-jobs' | Should BeNullOrEmpty
    }
}

Describe 'Printers: default printer' {
    It 'default printer ready = OK list' { (Get-Prn (New-PrinterFacts -Printers @($office)) 'prn-2-printers').TextKey | Should Be 'prnList' }
    It 'default printer offline (switched off, driver installed) = Info, not a fault (calibrated from a real user)' {
        $card = Get-Prn (New-PrinterFacts -Printers @((New-Printer 'Office LaserJet' -Default -Offline))) 'prn-2-printers'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'prnDefaultOffline'
        Get-ResultText $card 'title' | Should Be 'Default printer "Office LaserJet" is offline'
    }
    It 'default printer error = Warning' { (Get-Prn (New-PrinterFacts -Printers @((New-Printer 'Office LaserJet' 'Error' -Default))) 'prn-2-printers').Severity | Should Be 'Warning' }
    It 'default printer out of paper = Warning' { (Get-Prn (New-PrinterFacts -Printers @((New-Printer 'Office LaserJet' 'PaperOut' -Default))) 'prn-2-printers').Severity | Should Be 'Warning' }
    It 'another (not default) printer offline = OK' {
        (Get-Prn (New-PrinterFacts -Printers @($office, (New-Printer 'Old printer' -Offline))) 'prn-2-printers').Severity | Should Be 'OK'
    }
    It 'the list follows the language' {
        $card = Get-Prn (New-PrinterFacts -Printers @($office)) 'prn-2-printers'
        Get-ResultText $card 'summary' | Should Match '\(ready\) - default'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'summary' | Should Match '\(готовий\) - за замовчуванням' } finally { Set-Language -Code 'en' }
    }
}

Describe 'Printers: an offline printer is not a fault - real faults stay' {
    $offline = { param($Status = 'Normal', [switch]$Flag) New-Printer 'Home Inkjet' $Status -Default -Offline:$Flag }
    It 'every "not reachable" state of the default printer (WorkOffline, Offline, NotAvailable, ServerUnknown) = Info, no points' {
        foreach ($printer in (& $offline -Flag), (& $offline 'Offline'), (& $offline 'NotAvailable'), (& $offline 'ServerUnknown')) {
            $results = @(ConvertTo-PrinterResults -Facts (New-PrinterFacts -Printers @($printer)))
            $card = Get-Card $results 'prn-2-printers'
            $card.Severity | Should Be 'Info'
            $card.TextKey | Should Be 'prnDefaultOffline'
            Get-HealthScore -Results $results | Should Be 100                  # costs nothing
        }
    }
    It 'it may be accepted as "my setting" (like OneDrive switched off), and says why it is no fault - in both languages' {
        $card = Get-Prn (New-PrinterFacts -Printers @((& $offline -Flag))) 'prn-2-printers'
        $card.Source = 'Live'
        Test-CanAcknowledge -Result $card | Should Be $true
        Get-ResultText $card 'why' | Should Match 'not a problem of this PC'
        try { Set-Language -Code 'uk'; Get-ResultText $card 'why' | Should Match 'не проблема цього ПК' } finally { Set-Language -Code 'en' }
    }
    It 'a printer FAULT stays a Warning: error, paper jam, no paper, no toner, door open, needs a person' {
        foreach ($state in 'Error', 'PaperJam', 'PaperOut', 'NoToner', 'DoorOpen', 'UserIntervention') {
            $card = Get-Prn (New-PrinterFacts -Printers @((New-Printer 'Home Inkjet' $state -Default))) 'prn-2-printers'
            $card.Severity | Should Be 'Warning'
            $card.TextKey | Should Be 'prnDefaultProblem'
        }
        # a fault while it is also offline: the fault rules
        (Get-Prn (New-PrinterFacts -Printers @((New-Printer 'Home Inkjet' 'PaperJam' -Default -Offline))) 'prn-2-printers').Severity | Should Be 'Warning'
    }
    It 'in use while offline: a document stuck in its queue is still a Warning (the printer card stays Info)' {
        $old = $script:FixedNow.AddMinutes(-120)
        $results = @(ConvertTo-PrinterResults -Facts (New-PrinterFacts -Printers @((& $offline -Flag)) -Jobs @([pscustomobject]@{ Printer = 'Home Inkjet'; Id = 1; Status = 'Normal'; Submitted = $old })))
        (Get-Card $results 'prn-2-printers').Severity | Should Be 'Info'
        (Get-Card $results 'prn-3-jobs').Severity | Should Be 'Warning'
        $failed = @(ConvertTo-PrinterResults -Facts (New-PrinterFacts -Printers @((& $offline -Flag)) -Jobs @([pscustomobject]@{ Printer = 'Home Inkjet'; Id = 2; Status = 'Error, Printing'; Submitted = $script:FixedNow })))
        (Get-Card $failed 'prn-3-jobs').Severity | Should Be 'Warning'
    }
    It 'the Print Spooler stopped with printers installed stays Critical, offline printer or not' {
        (Get-Prn (New-PrinterFacts -Printers @((& $offline -Flag)) -Status 'Stopped' -StartType 'Automatic') 'prn-1-spooler').Severity | Should Be 'Critical'
    }
    It 'the config can make it a Warning again, per profile (printers.offlineWarningHome / offlineWarningWork; both 0 by default)' {
        Get-Threshold 'printers.offlineWarningHome' | Should Be 0
        Get-Threshold 'printers.offlineWarningWork' | Should Be 0
        $saved = @{ Limits = $script:PrinterLimits.Clone(); Profile = $script:Profile }
        try {
            $script:PrinterLimits.OfflineWarningHome = 1
            $script:Profile = 'home'
            (Get-Prn (New-PrinterFacts -Printers @((& $offline -Flag))) 'prn-2-printers').Severity | Should Be 'Warning'
            $script:Profile = 'work'
            (Get-Prn (New-PrinterFacts -Printers @((& $offline -Flag))) 'prn-2-printers').Severity | Should Be 'Info'
            $script:PrinterLimits.OfflineWarningWork = 1
            (Get-Prn (New-PrinterFacts -Printers @((& $offline -Flag))) 'prn-2-printers').Severity | Should Be 'Warning'
        }
        finally { $script:PrinterLimits = $saved.Limits; $script:Profile = $saved.Profile }
    }
    It 'both values are in thresholds.json with a reason; the printers check is re-rated on a profile switch' {
        $json = (Get-Content -LiteralPath $script:Paths.Thresholds -Raw -Encoding UTF8 | ConvertFrom-Json).printers
        foreach ($name in 'offlineWarningHome', 'offlineWarningWork') {
            $json.$name.value | Should Be 0
            if (-not $json.$name.description -or -not $json.$name.source) { throw "incomplete: printers.$name" }
        }
        @($script:CheckRegistry | Where-Object { $_.Id -eq 'printers' })[0].ProfileAware | Should Be $true
    }
}

Describe 'Printers: stuck jobs (error status or older than 60 min)' {
    $job = { param($Minutes, $Status = 'Normal') [pscustomobject]@{ Printer = 'Office LaserJet'; Id = 1; Status = $Status; Submitted = $script:FixedNow.AddMinutes(-$Minutes) } }
    $cases = @(
        @{ Name = 'no jobs = OK';                    Jobs = @();                                   Expected = 'OK' }
        @{ Name = 'job 59 min old = OK';             Jobs = @((& $job 59));                        Expected = 'OK' }
        @{ Name = 'job 60 min old = OK (boundary)';  Jobs = @((& $job 60));                        Expected = 'OK' }
        @{ Name = 'job 61 min old = Warning';        Jobs = @((& $job 61));                        Expected = 'Warning' }
        @{ Name = 'new job with error = Warning';    Jobs = @((& $job 1 'Error, Printing'));       Expected = 'Warning' }
        @{ Name = 'new job printing = OK';           Jobs = @((& $job 1 'Printing'));              Expected = 'OK' }
    )
    foreach ($c in $cases) {
        It $c.Name { (Get-Prn (New-PrinterFacts -Printers @($office) -Jobs $c.Jobs) 'prn-3-jobs').Severity | Should Be $c.Expected }
    }
    It 'the limit comes from thresholds.json (printers.stuckJobMinutes = 60)' { Get-Threshold 'printers.stuckJobMinutes' | Should Be 60 }
}

Describe 'Fix "Clear print queue and restart spooler"' {
    $fix = $script:FixRegistry['clearPrintQueue']
    It 'needs your decision: never in Fix all safe issues (it deletes documents for good)' { Test-FixBatchSafe -Fix $fix | Should Be $false }
    It 'steps: stop spooler -> delete job files (only if it stopped) -> start spooler (always)' {
        $steps = @(Resolve-FixSteps -Fix $fix)
        (Get-FixCommandText -Steps $steps) | Should Be 'Stop-Service -Force $true -Name Spooler; Clear-SpoolFolder; Start-Service -Name Spooler'
        $steps[1].RequiresPrevious | Should Be $true
        $steps[2].RequiresPrevious | Should Be $false
    }
    It 'offered only on stuck jobs (it deletes waiting documents)' {
        $offered = { param($key) @(Get-OfferedFixes -Result (New-ScanResult -CheckId printers -Severity Warning -TextKey $key) | ForEach-Object Id) }
        (& $offered 'prnJobsStuck') -contains 'clearPrintQueue' | Should Be $true
        foreach ($key in 'prnSpoolerStopped', 'prnSpoolerStoppedVirtual', 'prnDefaultProblem', 'prnSpoolerDisabled') { (& $offered $key) -contains 'clearPrintQueue' | Should Be $false }
    }
    It 'a stopped spooler gets "Start the Print Spooler" (deletes nothing, needs your decision, not on a disabled one)' {
        $start = $script:FixRegistry['startSpooler']
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $start)) | Should Be 'Start-Service -Name Spooler'
        Test-FixBatchSafe -Fix $start | Should Be $false
        @(Get-OfferedFixes -Result (New-ScanResult -CheckId printers -Severity Critical -TextKey 'prnSpoolerStopped') | ForEach-Object Id) -contains 'startSpooler' | Should Be $true
        @(Get-OfferedFixes -Result (New-ScanResult -CheckId printers -Severity Critical -TextKey 'prnSpoolerDisabled') | ForEach-Object Id) -contains 'startSpooler' | Should Be $false
    }
    It 'the real cleanup only ever uses C:\Windows\System32\spool\PRINTERS' {
        Get-SpoolFolder | Should Be ([IO.Path]::Combine([Environment]::SystemDirectory, 'spool\PRINTERS'))
        (Get-Command Clear-SpoolFolder).Definition | Should Not Match '-Folder'          # no way to pass another folder
    }
    It 'fake queue: deletes the job files in the folder, never sub-folders, links or anything outside' {
        $queue = Join-Path $TestDrive 'PRINTERS'
        $sub = Join-Path $queue 'sub'
        $outside = Join-Path $TestDrive 'Documents'
        New-Item -ItemType Directory -Path $queue, $sub, $outside | Out-Null
        foreach ($name in '00001.SPL', '00001.SHD', '00002.SPL', 'readme.txt') { Set-Content -Path (Join-Path $queue $name) -Value 'job' }
        Set-Content -Path (Join-Path $sub 'keep.SPL') -Value 'x'
        Set-Content -Path (Join-Path $outside 'cv.docx') -Value 'x'
        cmd.exe /c mklink /J (Join-Path $queue 'link') $outside | Out-Null
        $r = Remove-SpoolFiles -Folder $queue
        $r.Removed | Should Be 3
        $r.Failed | Should Be 0
        @(Get-ChildItem -Path $queue -File | ForEach-Object Name) -join ',' | Should Be 'readme.txt'      # only *.SPL / *.SHD job files
        Test-Path (Join-Path $sub 'keep.SPL') | Should Be $true
        Test-Path (Join-Path $outside 'cv.docx') | Should Be $true
    }
    It 'empty queue = 0 removed, no error' {
        $empty = Join-Path $TestDrive 'EMPTY'
        New-Item -ItemType Directory -Path $empty | Out-Null
        (Remove-SpoolFiles -Folder $empty).Removed | Should Be 0
    }
}
