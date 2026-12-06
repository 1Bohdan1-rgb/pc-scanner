. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'thresholds.json' {
    $json = Get-Content -LiteralPath $script:Paths.Thresholds -Raw -Encoding UTF8 | ConvertFrom-Json

    It 'every built-in default has an entry with value, description and source' {
        foreach ($key in $script:ThresholdDefaults.Keys) {
            $section, $name = $key -split '\.', 2
            $entry = $json.$section.$name
            if (-not $entry) { throw "missing in thresholds.json: $key" }
            if ($null -eq $entry.value -or -not $entry.description -or -not $entry.source) { throw "incomplete entry: $key" }
        }
    }
    It 'the file has no entries the code does not know' {
        # supportDates holds dates, not numbers: tests\Support.Tests.ps1 checks it; update: tests\Update.Tests.ps1;
        # vendorUtilities holds names and texts: tests\Calibration.Tests.ps1; driverUpdateTexts: tests\DriverUpdates.Tests.ps1
        $unknown = foreach ($section in @($json.PSObject.Properties | Where-Object { $_.Name -notin '_comment', 'supportDates', 'update', 'vendorUtilities', 'driverUpdateTexts', 'systemFiles', 'guardian' })) {
            foreach ($entry in $section.Value.PSObject.Properties) {
                if (-not $script:ThresholdDefaults.Contains("$($section.Name).$($entry.Name)")) { "$($section.Name).$($entry.Name)" }
            }
        }
        @($unknown).Count | Should Be 0
    }
    It 'values in the file equal the built-in defaults (so a missing file changes nothing)' {
        foreach ($key in $script:ThresholdDefaults.Keys) {
            $section, $name = $key -split '\.', 2
            [double]$json.$section.$name.value | Should Be ([double]$script:ThresholdDefaults[$key])
        }
    }
}

Describe 'thresholds.json missing or broken = built-in defaults + log warning' {
    $original = $script:Paths.Thresholds
    $logFile = Join-Path $script:Paths.Logs ('pcscanner-{0:yyyy-MM-dd}.log' -f (Get-Date))
    $bad = Join-Path $script:TestTemp 'thresholds-test.json'
    function Get-NewLogLines { param([int]$Before) @(Get-Content -LiteralPath $logFile -ErrorAction SilentlyContinue | Select-Object -Skip $Before) }
    function Get-LogLineCount { @(Get-Content -LiteralPath $logFile -ErrorAction SilentlyContinue).Count }

    try {
        It 'missing file: every value is the default, warning logged' {
            $before = Get-LogLineCount
            $script:Paths.Thresholds = Join-Path $script:TestTemp 'does-not-exist.json'
            Import-Thresholds
            foreach ($key in $script:ThresholdDefaults.Keys) { Get-Threshold $key | Should Be $script:ThresholdDefaults[$key] }
            (Get-NewLogLines $before) -join "`n" | Should Match 'WARN.*thresholds.json missing or broken'
        }
        It 'broken JSON: every value is the default, warning logged' {
            $before = Get-LogLineCount
            Set-Content -LiteralPath $bad -Value '{ "disk": { "criticalFreeGB": { "value": 99 }, broken' -Encoding UTF8
            $script:Paths.Thresholds = $bad
            Import-Thresholds
            Get-Threshold 'disk.criticalFreeGB' | Should Be 10
            Get-Threshold 'updates.warningDays' | Should Be 40
            (Get-NewLogLines $before) -join "`n" | Should Match 'WARN.*thresholds.json missing or broken'
        }
        It 'one bad value (text / negative): only that one falls back, the rest is read from the file' {
            $before = Get-LogLineCount
            $text = (Get-Content -LiteralPath $original -Raw -Encoding UTF8) -replace '"criticalFreeGB":(\s*)\{ "value": 10', '"criticalFreeGB":$1{ "value": "abc"' -replace '"warningFreeGB":(\s*)\{ "value": 25', '"warningFreeGB":$1{ "value": 30'
            $text = $text -replace '"offsetWarningSec":(\s*)\{ "value": 60', '"offsetWarningSec":$1{ "value": -5'
            Set-Content -LiteralPath $bad -Value $text -Encoding UTF8
            $script:Paths.Thresholds = $bad
            Import-Thresholds
            Get-Threshold 'disk.criticalFreeGB' | Should Be 10      # "abc" -> default
            Get-Threshold 'disk.warningFreeGB' | Should Be 30       # read from the file
            Get-Threshold 'time.offsetWarningSec' | Should Be 60    # negative -> default
            $log = (Get-NewLogLines $before) -join "`n"
            $log | Should Match "'disk.criticalFreeGB' is missing or not a number"
            $log | Should Match "'time.offsetWarningSec' is missing or not a number"
        }
    }
    finally {
        $script:Paths.Thresholds = $original
        Import-Thresholds
        Remove-Item -LiteralPath $bad -ErrorAction SilentlyContinue
    }
}
