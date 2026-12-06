. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Every text the code can ask for exists in BOTH language files.
Describe 'Texts: en.json and uk.json are complete' {
    $tables = @{}
    foreach ($code in 'en', 'uk') {
        $table = @{}
        # the app's texts, and the remote module's where it is there (the public edition has none)
        foreach ($folder in 'src\lang', 'src\remote\lang') {
            $path = Join-Path $script:RepoRoot "$folder\$code.json"
            if (Test-Path -LiteralPath $path) { ConvertTo-FlatTable -Node (Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json) -Prefix '' -Table $table }
        }
        $tables[$code] = $table
    }
    function Get-MissingKeys { param([string[]]$Keys) foreach ($k in $Keys) { foreach ($code in 'en', 'uk') { if (-not $tables[$code].ContainsKey($k)) { "$code`: $k" } } } }

    It 'both files have exactly the same keys' {
        @($tables.en.Keys | Where-Object { -not $tables.uk.ContainsKey($_) }) -join ', ' | Should Be ''
        @($tables.uk.Keys | Where-Object { -not $tables.en.ContainsKey($_) }) -join ', ' | Should Be ''
    }
    It 'every fix has title, short, what and its note / item texts' {
        $keys = foreach ($fix in $script:FixRegistry.Values) {
            foreach ($f in 'title', 'short', 'what') { "fixes.$($fix.Id).$f" }
            if ($fix.NoteKey) { $fix.NoteKey }
            if ($fix.StillExplainKey) { $fix.StillExplainKey }
            foreach ($item in $fix.Items) { "fixes.$($fix.Id).item.$item" }
        }
        @(Get-MissingKeys $keys) -join ', ' | Should Be ''
    }
    It 'every check has a progress text and a category name' {
        @(Get-MissingKeys @($script:CheckRegistry | ForEach-Object { "checks.$($_.Id)"; "category.$($_.Id)" })) -join ', ' | Should Be ''
    }
    It 'every text key written in the code exists' {
        $sections = @($tables.en.Keys | ForEach-Object { $_.Split('.')[0] } | Select-Object -Unique)
        $dynamic = @('scan.hint', 'stop.x', 'time.windows.com')       # completed in code ("scan.hint" + mode) or not a text
        $keys = foreach ($file in Get-ChildItem (Join-Path $script:RepoRoot 'src') -Recurse -Include *.ps1, *.xaml) {
            $text = Get-Content $file.FullName -Raw -Encoding UTF8
            foreach ($m in [regex]::Matches($text, "(?:'|""|@|DynamicResource\s+)([a-zA-Z]+(?:\.[A-Za-z0-9]+)+)")) {
                $key = $m.Groups[1].Value
                if ($sections -notcontains $key.Split('.')[0] -or $key -match '\.(ps1|json|xaml|exe|log)$') { continue }
                if ($script:ThresholdDefaults.Contains($key) -or $dynamic -contains $key) { continue }
                if (@($tables.en.Keys | Where-Object { $_.StartsWith($key + '.') }).Count) { continue }      # used as a prefix
                $key
            }
        }
        @(Get-MissingKeys @($keys | Select-Object -Unique)) -join ', ' | Should Be ''
    }
    It 'every result text has a title and a summary' {
        $titles = @($tables.en.Keys | Where-Object { $_ -match '^result\.[^.]+\.title$' })
        @(Get-MissingKeys @($titles | ForEach-Object { $_ -replace '\.title$', '.summary' })) -join ', ' | Should Be ''
    }
}
