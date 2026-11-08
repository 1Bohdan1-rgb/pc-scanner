. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')      # background runner functions (nothing runs on load)

Describe 'Repair: SFC result in plain words' {
    $cases = @(
        @{ Name = 'no problems';          Text = 'Verification 100% complete. Windows Resource Protection did not find any integrity violations.'; Expected = 'clean' }
        @{ Name = 'found and repaired';   Text = "Windows Resource Protection found corrupt files and successfully repaired them.`nFor online repairs, details are included in the CBS log file"; Expected = 'repaired' }
        @{ Name = 'could not repair all'; Text = 'Windows Resource Protection found corrupt files but was unable to fix some of them.'; Expected = 'partial' }
        @{ Name = 'could not run';        Text = 'Windows Resource Protection could not perform the requested operation.'; Expected = 'failed' }
        @{ Name = 'repair pending';       Text = 'There is a system repair pending which requires reboot to complete.'; Expected = 'failed' }
        @{ Name = 'message wrapped over two lines'; Text = "Windows Resource Protection did not find any`r`nintegrity violations."; Expected = 'clean' }
        @{ Name = 'other language = unknown'; Text = 'Ochrana prostředků systému Windows nenalezla žádné narušení integrity.'; Expected = 'unknown' }
        @{ Name = 'empty output = unknown';   Text = ''; Expected = 'unknown' }
    )
    foreach ($c in $cases) {
        It "$($c.Name) = $($c.Expected)" { Get-SfcOutcome -Output $c.Text | Should Be $c.Expected }
    }
}

Describe 'Repair: pre-checks (admin, internet, >= 10 GB free)' {
    It 'all fine = can start' { @(Get-RepairPrecheckProblems -IsAdmin $true -InternetOk $true -FreeGB 50 -MinFreeGB 10).Count | Should Be 0 }
    It 'exactly 10 GB free = can start (boundary)' { @(Get-RepairPrecheckProblems -IsAdmin $true -InternetOk $true -FreeGB 10 -MinFreeGB 10).Count | Should Be 0 }
    It '9.9 GB free = blocked: space' { Get-RepairPrecheckProblems -IsAdmin $true -InternetOk $true -FreeGB 9.9 -MinFreeGB 10 | Should Be 'fix.precheck.space' }
    It 'no internet = blocked: internet' { Get-RepairPrecheckProblems -IsAdmin $true -InternetOk $false -FreeGB 50 -MinFreeGB 10 | Should Be 'fix.precheck.internet' }
    It 'not admin = blocked: admin' { Get-RepairPrecheckProblems -IsAdmin $false -InternetOk $true -FreeGB 50 -MinFreeGB 10 | Should Be 'fix.precheck.admin' }
    It 'everything missing = all three reasons, each explained' {
        $problems = @(Get-RepairPrecheckProblems -IsAdmin $false -InternetOk $false -FreeGB 1 -MinFreeGB 10)
        $problems.Count | Should Be 3
        foreach ($key in $problems) { Get-Text -Key $key | Should Not Be $key }      # a real text exists
    }
    It 'the limit comes from thresholds.json (repair.minFreeGB = 10)' { Get-Threshold 'repair.minFreeGB' | Should Be 10 }
}

Describe 'Repair: summary after the run' {
    $step = { param($code, [string]$out = '', [switch]$Skipped) [pscustomobject]@{ ExitCode = $code; Output = $out; Error = $null; TimedOut = $false; Skipped = [bool]$Skipped } }
    It 'DISM failed = SFC not run, code shown, advice given' {
        $run = [pscustomobject]@{ Steps = @((& $step -2146498529), (& $step $null -Skipped)) }
        $s = Get-RepairSummary -Run $run
        $s.Key | Should Be 'fixes.repairSystem.result.dismFailed'
        $s.Arguments.code | Should Be '0x800F081F'
        $s.Log | Should Match 'sfc not run'
    }
    It 'DISM ok + SFC clean = "no problems found" and a restart suggestion' {
        $run = [pscustomobject]@{ Steps = @((& $step 0), (& $step 0 'Windows Resource Protection did not find any integrity violations.')) }
        $s = Get-RepairSummary -Run $run
        $s.Key | Should Be 'fixes.repairSystem.result.clean'
        $s.Notes -contains 'fixes.repairSystem.result.restart' | Should Be $true
    }
    It 'SFC could not repair everything = advice to restart and run again' {
        $run = [pscustomobject]@{ Steps = @((& $step 0), (& $step 0 'Windows Resource Protection found corrupt files but was unable to fix some of them.')) }
        (Get-RepairSummary -Run $run).Notes -contains 'fixes.repairSystem.result.partialAdvice' | Should Be $true
    }
}

Describe 'Live progress from DISM / SFC output' {
    It 'DISM bar' { Get-ProgressPercent '[==========                 18.4%                          ]' | Should Be 18.4 }
    It 'DISM 100%' { Get-ProgressPercent '[==========================100.0%==========================]' | Should Be 100 }
    It 'SFC line' { Get-ProgressPercent 'Verification 45% complete.' | Should Be 45 }
    It 'decimal comma' { Get-ProgressPercent '[====   62,3%   ]' | Should Be 62.3 }
    It 'no percent = nothing' { Get-ProgressPercent 'Beginning system scan.  This process will take some time.' | Should BeNullOrEmpty }
}

Describe 'Runner safety' {
    It 'DISM /ResetBase is refused before anything starts' {
        { Invoke-AllowedProcess -File 'dism.exe' -Arguments @('/Online', '/Cleanup-Image', '/StartComponentCleanup', '/ResetBase') } | Should Throw 'not allowed'
    }
    It 'live-progress reading with UTF-16 output works (w32tm /? only prints help)' {
        $progress = [hashtable]::Synchronized(@{})
        $result = Invoke-AllowedProcess -File 'w32tm.exe' -Arguments @('/?') -TimeoutMs 20000 -Progress $progress -Encoding Unicode
        $result.Error | Should BeNullOrEmpty
        $result.TimedOut | Should Be $false
        $result.ExitCode | Should Not BeNullOrEmpty
    }
    It 'an executable outside the allowlist is refused' {
        { Invoke-AllowedProcess -File 'cmd.exe' -Arguments @('/c', 'echo') } | Should Throw 'Not in the allowlist'
    }
    It 'step 2 (RequiresPrevious) is skipped when step 1 failed' {
        # both executables are outside the allowlist: nothing can run, step 1 fails with an error
        $run = Invoke-FixSteps -Steps @(
            @{ File = 'not-allowed-1.exe'; Args = @() }
            @{ File = 'not-allowed-2.exe'; Args = @(); RequiresPrevious = $true }
        )
        $run.Steps[0].Error | Should Match 'allowlist'
        $run.Steps[1].Skipped | Should Be $true
        $run.Success | Should Be $false
    }
    It 'the cleanup never uses /ResetBase and the repair runs DISM before SFC' {
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $script:FixRegistry['freeDiskSpace'])) | Should Not Match 'ResetBase'
        $repair = @(Resolve-FixSteps -Fix $script:FixRegistry['repairSystem'])
        $repair[0].File | Should Be 'dism.exe'
        $repair[1].File | Should Be 'sfc.exe'
        $repair[1].RequiresPrevious | Should Be $true
    }
}

Describe 'Disk cleanup: personal folders are never touched' {
    $roots = @('C:\Users\Test\AppData\Local\Temp', 'C:\Windows\Temp')
    $personal = @('C:\Users\Test\Downloads', 'C:\Users\Test\Documents', 'C:\Users\Test\Desktop', 'C:\Users\Test\OneDrive')
    $cases = @(
        @{ Path = 'C:\Users\Test\AppData\Local\Temp\setup.log'; Expected = $true }
        @{ Path = 'C:\Windows\Temp\x\y.tmp'; Expected = $true }
        @{ Path = 'C:\Users\Test\Downloads\photo.jpg'; Expected = $false }
        @{ Path = 'C:\Users\Test\Documents\cv.docx'; Expected = $false }
        @{ Path = 'C:\Users\Test\Desktop\notes.txt'; Expected = $false }
        @{ Path = 'C:\Users\Test\AppData\Local\Temp\..\..\..\Downloads\photo.jpg'; Expected = $false }   # "..\" trick
        @{ Path = 'C:\Users\Test\AppData\Local\Temp'; Expected = $false }                              # the root itself
        @{ Path = 'C:\Users\Test\AppData\Local\TempOther\a.tmp'; Expected = $false }                   # similar name
        @{ Path = 'C:\Windows\System32\drivers\etc\hosts'; Expected = $false }
    )
    foreach ($c in $cases) {
        It "$($c.Path) = $(if ($c.Expected) { 'may be cleaned' } else { 'never' })" {
            Test-CleanupPathAllowed -Path $c.Path -Roots $roots -Personal $personal | Should Be $c.Expected
        }
    }
    It 'a temp folder configured inside Documents is not cleaned' {
        Test-CleanupPathAllowed -Path 'C:\Users\Test\Documents\Temp\a.tmp' -Roots @('C:\Users\Test\Documents\Temp') -Personal $personal | Should Be $false
    }
    It 'on this PC the personal list includes Downloads, Documents and Desktop, and no temp root is inside them' {
        $realPersonal = Get-PersonalFolders
        foreach ($name in 'Downloads', 'Documents', 'Desktop') { @($realPersonal | Where-Object { $_ -like "*\$name" }).Count | Should BeGreaterThan 0 }
        foreach ($root in Get-CleanupTempRoots) { Test-CleanupPathAllowed -Path (Join-Path $root 'x.tmp') | Should Be $true }
    }
    It 'old files are found, new files and anything behind a link (junction) are not' {
        $root = Join-Path $TestDrive 'temp'
        $outside = Join-Path $TestDrive 'personal'
        New-Item -ItemType Directory -Path $root, $outside | Out-Null
        foreach ($name in 'old.tmp', 'new.tmp') { Set-Content -Path (Join-Path $root $name) -Value 'x' }
        Set-Content -Path (Join-Path $outside 'keep.txt') -Value 'x'
        (Get-Item (Join-Path $root 'old.tmp')).LastWriteTime = (Get-Date).AddDays(-3)
        (Get-Item (Join-Path $outside 'keep.txt')).LastWriteTime = (Get-Date).AddDays(-3)
        cmd.exe /c mklink /J (Join-Path $root 'link') $outside | Out-Null
        $found = Get-TempCleanupCandidates -Roots @($root) -OlderThanDays 1
        @($found.Files | ForEach-Object { $_.Name }) -join ',' | Should Be 'old.tmp'
    }
}

Describe 'Disk cleanup: choice and summary' {
    It 'items with something to free are ticked, empty ones are not' {
        Get-CleanupItemDefault -Item 'temp' -Bytes 800MB | Should Be $true
        Get-CleanupItemDefault -Item 'recycle' -Bytes 0 | Should Be $false
    }
    It 'the Recycle Bin is never ticked by default (your deleted files - cannot be undone)' { Get-CleanupItemDefault -Item 'recycle' -Bytes 2GB | Should Be $false }
    It 'Windows Update cleanup (slow, size unknown) is not ticked by default' { Get-CleanupItemDefault -Item 'wuCleanup' -Bytes $null | Should Be $false }
    It 'sizes read in MB / GB' {
        Format-CleanupSize -Bytes 850MB | Should Be '850 MB'
        Format-CleanupSize -Bytes 2.5GB | Should Be '2.5 GB'
        Format-CleanupSize -Bytes $null | Should Be 'size known only after cleaning'
    }
    It 'freed space = free after - free before' {
        $run = [pscustomobject]@{ FreeBefore = 21GB; FreeAfter = 22.5GB; Steps = @() }
        $s = Get-CleanupSummary -Run $run
        $s.Arguments.freed | Should Be 1.5
        $s.Log | Should Be 'freed 1.5 GB, now 22.5 GB free'
    }
    It 'more than 2 GB freed works (no Int32 overflow)' {
        (Get-CleanupSummary -Run ([pscustomobject]@{ FreeBefore = 20GB; FreeAfter = 28.5GB; Steps = @() })).Arguments.freed | Should Be 8.5
    }
    It 'offered only on the system drive card' {
        $c = New-ScanResult -CheckId disk -Severity Warning -TextKey diskSpaceWarning -TextArgs @{ drive = $env:SystemDrive }
        $d = New-ScanResult -CheckId disk -Severity Warning -TextKey diskSpaceWarning -TextArgs @{ drive = 'Z:' }
        @(Get-OfferedFixes -Result $c | ForEach-Object Id) -contains 'freeDiskSpace' | Should Be $true
        @(Get-OfferedFixes -Result $d | ForEach-Object Id) -contains 'freeDiskSpace' | Should Be $false
    }
    It 'repair offered on a damaged component store, not on a healthy one' {
        @(Get-OfferedFixes -Result (New-ScanResult -CheckId integrity -Severity Warning -TextKey sysRepairable) | ForEach-Object Id) -contains 'repairSystem' | Should Be $true
        @(Get-OfferedFixes -Result (New-ScanResult -CheckId integrity -Severity OK -TextKey sysHealthy) | ForEach-Object Id) -contains 'repairSystem' | Should Be $false
    }
}

Describe 'Clean Windows Update download cache' {
    $fix = $script:FixRegistry['cleanWuCache']
    It 'offered only above 1 GB (thresholds.json updates.downloadCacheOfferGB)' {
        Test-WuCacheWorthCleaning -Bytes 0.9GB -MinGB 1 | Should Be $false
        Test-WuCacheWorthCleaning -Bytes 1GB -MinGB 1 | Should Be $false
        Test-WuCacheWorthCleaning -Bytes 1.1GB -MinGB 1 | Should Be $true
        Test-WuCacheWorthCleaning -Bytes $null -MinGB 1 | Should Be $false       # size unknown (not admin) = not offered
        Get-Threshold 'updates.downloadCacheOfferGB' | Should Be 1
    }
    It 'hidden everywhere before a disk check measured the cache' {
        $saved = $script:CheckFacts; $script:CheckFacts = @{}
        try { Test-FixAvailable -Fix $fix | Should Be $false } finally { $script:CheckFacts = $saved }
    }
    It 'pre-checks: a pending restart or a running update installation stop it, each explained' {
        @(Get-WuCachePrecheckProblems -RebootPending $false -InstallRunning $false).Count | Should Be 0
        Get-WuCachePrecheckProblems -RebootPending $true -InstallRunning $false | Should Be 'fixes.cleanWuCache.precheck.reboot'
        Get-WuCachePrecheckProblems -RebootPending $false -InstallRunning $true | Should Be 'fixes.cleanWuCache.precheck.installing'
        foreach ($key in @(Get-WuCachePrecheckProblems -RebootPending $true -InstallRunning $true)) { Get-Text -Key $key | Should Not Be $key }
    }
    It 'never in "Fix all safe issues" - it is under "Needs your decision"' {
        Test-FixBatchSafe -Fix $fix | Should Be $false
        $script:CheckFacts = @{ disk = [pscustomobject]@{ WuCacheBytes = 8GB } }
        try {
            $plan = Get-FixPlan -Results @((New-ScanResult -Id 'disk-space-C' -CheckId disk -Severity Warning -TextKey diskSpaceWarning -TextArgs @{ drive = $env:SystemDrive }))
            @($plan.Decide | ForEach-Object { $_.Fix.Id }) -contains 'cleanWuCache' | Should Be $true
            @($plan.Safe | ForEach-Object { $_.Fix.Id }) -contains 'cleanWuCache' | Should Be $false
        }
        finally { $script:CheckFacts = @{} }
    }
    It 'steps: stop wuauserv + bits -> delete (only if both stopped) -> start both (always)' {
        $steps = @(Resolve-FixSteps -Fix $fix)
        (Get-FixCommandText -Steps $steps) | Should Be 'Stop-Service -Force $true -Name wuauserv; Stop-Service -Force $true -Name bits; Clear-WuDownloadCache; Start-Service -Name wuauserv; Start-Service -Name bits'
        $steps[2].RequiresPrevious | Should Be $true
        $steps[3].RequiresPrevious | Should Be $false
        $steps[4].RequiresPrevious | Should Be $false
    }
    It 'when stopping fails: the delete is skipped, but the start steps still run' {
        # nothing here can run (not allowlisted): only the order / skip logic is exercised
        $run = Invoke-FixSteps -Steps @(
            @{ File = 'stop-fails.exe'; Args = @() }
            @{ Action = 'Clear-WuDownloadCache'; RequiresPrevious = $true }
            @{ File = 'start-attempt.exe'; Args = @() }
        )
        $run.Steps[1].Skipped | Should Be $true
        $run.Steps[2].Skipped | Should Be $false
        $run.Steps[2].Error | Should Match 'allowlist'          # it was attempted
    }
    It 'only ever deletes inside C:\Windows\SoftwareDistribution\Download' {
        Get-WuDownloadFolder | Should Be ([IO.Path]::Combine($env:windir, 'SoftwareDistribution\Download'))
        (Get-Command Clear-WuDownloadCache).Definition | Should Match 'Get-WuDownloadFolder'
    }
    It 'fake cache: all files and emptied sub-folders go, the folder itself and a linked folder stay' {
        $cache = Join-Path $TestDrive 'Download'
        $sub = Join-Path $cache '0a1b2c3d'
        $outside = Join-Path $TestDrive 'Pictures'
        New-Item -ItemType Directory -Path $cache, $sub, $outside | Out-Null
        Set-Content -Path (Join-Path $cache 'a.cab') -Value 'x'
        Set-Content -Path (Join-Path $sub 'b.psf') -Value 'x'
        Set-Content -Path (Join-Path $outside 'holiday.jpg') -Value 'x'
        cmd.exe /c mklink /J (Join-Path $cache 'link') $outside | Out-Null
        $r = Remove-FolderContents -Roots @($cache) -OlderThanDays 0
        $r.Deleted | Should Be 2
        Test-Path $cache | Should Be $true
        Test-Path $sub | Should Be $false
        Test-Path (Join-Path $outside 'holiday.jpg') | Should Be $true
    }
    It 'summary: freed GB, and a clear warning when a service did not start again' {
        $ok = { param($cmd) [pscustomobject]@{ Command = $cmd; ExitCode = 0; Error = $null; TimedOut = $false } }
        $run = [pscustomobject]@{ FreeBefore = 30GB; FreeAfter = 38.5GB; Steps = @((& $ok 'Stop-Service'), (& $ok 'Stop-Service'), (& $ok 'Clear-WuDownloadCache'), (& $ok 'Start-Service'), (& $ok 'Start-Service')) }
        $s = Get-WuCacheSummary -Run $run
        $s.Arguments.freed | Should Be 8.5
        $s.Notes | Should Be 'fixes.cleanWuCache.result.servicesOk'
        $s.Log | Should Be 'freed 8.5 GB; services started again'
        $run.Steps[4] = [pscustomobject]@{ Command = 'Start-Service'; ExitCode = 1; Error = 'Cannot start service bits'; TimedOut = $false }
        (Get-WuCacheSummary -Run $run).Notes | Should Be 'fixes.cleanWuCache.result.servicesFailed'
    }
}
