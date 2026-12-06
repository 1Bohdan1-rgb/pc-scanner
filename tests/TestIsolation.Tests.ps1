. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The tests never write next to the app: every path PC Scanner or the guardian WRITES (settings, state, logs, reports,
# requests ...) points into the test run's own temp folder. Only what the app ships and only reads (src\, assets\) may
# stay where it is. A new writable path that is not redirected in TestHelpers.ps1 fails here.

Describe 'Test isolation: nothing writable points next to the app' {
    It 'every path under the app folder is one the app only reads (src\ or assets\)' {
        $root = [IO.Path]::GetFullPath($script:AppRoot).TrimEnd('\') + '\'
        $readOnly = @(($root + 'src\'), ($root + 'assets\'))
        # an entry can be one path or a list of them (EngineFiles)
        $outside = foreach ($key in @($script:Paths.Keys | Sort-Object)) {
            foreach ($path in @($script:Paths[$key] | Where-Object { $_ } | ForEach-Object { [string]$_ })) {
                $full = [IO.Path]::GetFullPath($path)
                if (-not $full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { continue }
                if (@($readOnly | Where-Object { $full.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }).Count) { continue }
                "$key=$full"
            }
        }
        (@($outside) -join ' | ') | Should Be ''
    }
    It 'the guardian''s state and its request to PC Scanner live in the test temp folder' {
        $temp = [IO.Path]::GetFullPath($script:TestTemp).TrimEnd('\') + '\'
        foreach ($key in 'GuardianState', 'GuardianRequest', 'Settings', 'StartupChanges', 'Acknowledged', 'Logs', 'Reports') {
            [IO.Path]::GetFullPath([string]$script:Paths[$key]).StartsWith($temp, [StringComparison]::OrdinalIgnoreCase) | Should Be $true
        }
    }
    It 'a guardian tick with the default state path writes into the test temp folder, not the real guardian-state.json' {
        $real = Join-Path $script:AppRoot 'guardian-state.json'
        $before = if (Test-Path -LiteralPath $real) { (Get-FileHash -LiteralPath $real).Hash } else { 'none' }
        $config = @{}
        $base = Get-GuardianConfig
        foreach ($level in $base.Keys) { if ($base[$level] -is [hashtable]) { $config[$level] = @{} + $base[$level] } else { $config[$level] = $base[$level] } }
        $config.enabled = $true
        [void](Invoke-GuardianTick -Now (Get-Date '2026-11-26 06:00') -Config $config)          # no -StatePath: the default one
        Test-Path -LiteralPath $script:Paths.GuardianState | Should Be $true
        $after = if (Test-Path -LiteralPath $real) { (Get-FileHash -LiteralPath $real).Hash } else { 'none' }
        $after | Should Be $before
    }
}
