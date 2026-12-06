<#
    Runs every tests\*.Tests.ps1 with Pester (the version built into Windows PowerShell 5.1 is enough)
    and prints a short PASS / FAIL summary per group. Exit code = number of failed tests (0 = all passed).
    Started by RunTests.bat; nothing on the PC is read or changed - the tests use fake data.
#>
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$pester = Get-Module -ListAvailable Pester | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pester) {
    Write-Host 'Pester was not found. It is part of Windows PowerShell 5.1 (C:\Program Files\WindowsPowerShell\Modules\Pester).' -ForegroundColor Red
    exit 1
}
Import-Module $pester.Path
Write-Host ("Pester {0} - running tests in {1}" -f $pester.Version, $PSScriptRoot)
Write-Host ''

# tests\vm\VmDriverSwap.Integration.ps1 changes a real driver: never here (not *.Tests.ps1, and its tag excluded too)
$run = Invoke-Pester -Script $PSScriptRoot -ExcludeTag 'VmDriverSwap' -PassThru -Quiet

# Pester 3.x uses .Result 'Passed' / 'Failed'; newer versions keep the same property on each test
$tests = @($run.TestResult)
$groups = $tests | Group-Object Describe
Write-Host ('=' * 78)
foreach ($group in $groups) {
    $failed = @($group.Group | Where-Object { $_.Result -eq 'Failed' })
    $skipped = @($group.Group | Where-Object { $_.Result -eq 'Inconclusive' })      # e.g. checks of src\remote in the public edition
    $status = if ($failed.Count) { 'FAIL' } else { 'PASS' }
    $color = if ($failed.Count) { 'Red' } else { 'Green' }
    Write-Host (" {0}  " -f $status) -ForegroundColor $color -NoNewline
    Write-Host ("{0,3}/{1,-3} {2}{3}" -f ($group.Count - $failed.Count - $skipped.Count), $group.Count, $group.Name, $(if ($skipped.Count) { "  ($($skipped.Count) skipped: not in this edition)" } else { '' }))
    foreach ($test in $failed) {
        Write-Host ("        x {0}" -f $test.Name) -ForegroundColor Red
        foreach ($line in @(($test.FailureMessage -split "`n") | Select-Object -First 3)) { Write-Host ("          {0}" -f $line.TrimEnd()) -ForegroundColor DarkGray }
    }
}
Write-Host ('=' * 78)
$total = $tests.Count
$skippedTotal = @($tests | Where-Object { $_.Result -eq 'Inconclusive' }).Count
if ($run.FailedCount -eq 0) {
    Write-Host (" ALL TESTS PASSED: {0} of {1}{2}  ({3:N1} s)" -f ($total - $skippedTotal), $total, $(if ($skippedTotal) { ", $skippedTotal skipped (not in this edition)" } else { '' }), $run.Time.TotalSeconds) -ForegroundColor Green
}
else {
    Write-Host (" FAILED: {0} of {1} tests  (passed {2})" -f $run.FailedCount, $total, $run.PassedCount) -ForegroundColor Red
}
Write-Host ('=' * 78)
exit $run.FailedCount
