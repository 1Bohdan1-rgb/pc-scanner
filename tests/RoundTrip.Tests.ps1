. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Performance.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Hygiene.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Support.Collect.ps1')

# Facts must survive the serializer Remoting uses. This file also runs the REAL collectors of this PC, once each and
# read-only, because that is the only way to see what they really return. Everything else in the suite uses fake data.

function Invoke-RoundTrip { param($Value) [Management.Automation.PSSerializer]::Deserialize([Management.Automation.PSSerializer]::Serialize($Value, 8)) }

# Every value under a fact, as "path = value" text; compares an original with its copy.
function Get-FactLines {
    param($Node, [string]$Path = 'facts', [int]$Depth = 0)
    if ($Depth -gt 12) { return "$Path = (too deep)" }
    if ($null -eq $Node) { return "$Path = null" }
    if ($Node -is [string] -or $Node -is [ValueType]) {
        if ($Node -is [datetime]) { return "$Path = $($Node.ToUniversalTime().ToString('o'))" }
        if ($Node -is [double] -or $Node -is [single]) { return "$Path = $(([double]$Node).ToString('R', [Globalization.CultureInfo]::InvariantCulture))" }
        return "$Path = $([string]$Node)"
    }
    if ($Node -is [Collections.IDictionary]) {
        foreach ($key in @($Node.Keys | Sort-Object { [string]$_ })) { Get-FactLines $Node[$key] "$Path[$key]" ($Depth + 1) }
        return "$Path = dictionary of $($Node.Count)"
    }
    if ($Node -is [Collections.IEnumerable]) {
        $i = 0
        foreach ($item in $Node) { Get-FactLines $item "$Path[$i]" ($Depth + 1); $i++ }
        return "$Path = list of $i"
    }
    foreach ($property in @($Node.PSObject.Properties | Where-Object { $_.MemberType -in 'NoteProperty', 'Property' } | Sort-Object Name)) {
        Get-FactLines $property.Value "$Path.$($property.Name)" ($Depth + 1)
    }
}

# Paths of objects that have no properties at all: what an "empty" value turns into.
function Get-EmptyObjectPaths {
    param($Node, [string]$Path = 'facts', [int]$Depth = 0)
    if ($null -eq $Node -or $Depth -gt 12 -or $Node -is [string] -or $Node -is [ValueType]) { return }
    if ($Node -is [Collections.IDictionary]) { foreach ($key in @($Node.Keys)) { Get-EmptyObjectPaths $Node[$key] "$Path[$key]" ($Depth + 1) }; return }
    if ($Node -is [Collections.IEnumerable]) { $i = 0; foreach ($item in $Node) { Get-EmptyObjectPaths $item "$Path[$i]" ($Depth + 1); $i++ }; return }
    $properties = @($Node.PSObject.Properties | Where-Object { $_.MemberType -in 'NoteProperty', 'Property' })
    if (-not $properties.Count) { return $Path }
    foreach ($property in $properties) { Get-EmptyObjectPaths $property.Value "$Path.$($property.Name)" ($Depth + 1) }
}

Describe 'Round trip: Get-ValueOrNull' {
    It 'a value that is nothing becomes a real $null, and stays $null after the serializer' {
        $facts = [pscustomobject]@{ Field = Get-ValueOrNull $(if ($false) { 1 }) }
        $null -eq $facts.Field | Should Be $true
        $null -eq (Invoke-RoundTrip $facts).Field | Should Be $true
    }
    It 'proof of the problem: without it the copy is an empty object, not $null' {
        $copy = Invoke-RoundTrip ([pscustomobject]@{ Field = $(if ($false) { 1 }) })
        $null -eq $copy.Field | Should Be $false
        @(Get-EmptyObjectPaths $copy) | Should Be 'facts.Field'
    }
    It 'real values pass unchanged, also the ones that look empty' {
        Get-ValueOrNull $(if ($true) { 'text' }) | Should Be 'text'
        Get-ValueOrNull $(if ($true) { 0 }) | Should Be 0
        Get-ValueOrNull $(if ($true) { $false }) | Should Be $false
        Get-ValueOrNull $(if ($true) { '' }) | Should Be ''
        @(Get-ValueOrNull $(if ($true) { @(1, 2) })).Count | Should Be 2
    }
    It 'it is defined in one shared file, and every background job loads that file first' {
        (Get-Command Get-ValueOrNull).ScriptBlock.File | Should Match 'src\\engine\\Facts\.ps1$'
        (Get-Command Start-BackgroundJob).Definition | Should Match 'Paths\.EngineFiles'
        $script:Paths.EngineFiles[0] | Should Match 'Facts\.ps1$'
    }
}

Describe 'Round trip: the pattern cannot come back' {
    $files = @(Get-ChildItem (Join-Path $script:RepoRoot 'src') -Recurse -Filter '*.Collect.ps1') + @(Get-Item (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')) + @(Get-ChildItem (Join-Path $script:RepoRoot 'src\engine') -Filter '*.ps1')
    foreach ($file in $files) {
        It "$($file.Name): every field set from `$(if ...) without else goes through Get-ValueOrNull" {
            $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            $found = $ast.FindAll({
                    param($node)
                    if ($node -isnot [Management.Automation.Language.SubExpressionAst]) { return $false }
                    $statements = @($node.SubExpression.Statements)
                    if ($statements.Count -ne 1 -or $statements[0] -isnot [Management.Automation.Language.IfStatementAst] -or $statements[0].ElseClause) { return $false }
                    # a value kept in a field: "Name = $(if ...)" in @{ } or "$x.Name = $(if ...)". An argument or a filtered list never reaches the facts.
                    $holder = $node.Parent
                    if ($holder -is [Management.Automation.Language.CommandExpressionAst]) { $holder = $holder.Parent }
                    if ($holder -is [Management.Automation.Language.PipelineAst]) { $holder = $holder.Parent }
                    $holder -is [Management.Automation.Language.HashtableAst] -or $holder -is [Management.Automation.Language.AssignmentStatementAst]
                }, $true)
            @($found | ForEach-Object { "line $($_.Extent.StartLineNumber)" }) -join ', ' | Should Be ''
        }
    }
}

Describe 'Round trip: the fields that held the empty value' {
    It 'performance: no Fast Startup key and no policy gives a state, not an error' {
        $info = [pscustomobject]@{ Setting = Get-ValueOrNull $(if ($false) { 1 }); Hibernate = $true; Policy = Get-ValueOrNull $(if ($false) { 1 }) }
        Get-FastStartupState -Info (Invoke-RoundTrip $info) | Should Be $null
        $info.Setting = 1
        Get-FastStartupState -Info (Invoke-RoundTrip $info) | Should Be 'on'
        $info.Setting = 0
        Get-FastStartupState -Info (Invoke-RoundTrip $info) | Should Be 'off'
    }
    It 'performance: a Store app manifest without names' {
        $task = @(ConvertFrom-StoreManifest -Text '<Package><Applications><StartupTask TaskId="T" Enabled="true" DisplayName="N"/></Applications></Package>')[0]
        $copy = Invoke-RoundTrip $task
        $null -eq $copy.PackageName | Should Be $true
        $null -eq $copy.Publisher | Should Be $true
    }
    It 'hygiene: no certificate expiring has no soonest day' {
        $result = Select-ExpiringCertificates -Certificates @() -Now $script:FixedNow
        $null -eq (Invoke-RoundTrip $result).SoonestDays | Should Be $true
    }
    It 'support: a pipeline with no output (not in the Insider programme) stays $null too' {
        $branch = @('', '') | Where-Object { $_ } | Select-Object -First 1
        $null -eq (Invoke-RoundTrip ([pscustomobject]@{ InsiderBranch = Get-ValueOrNull $branch })).InsiderBranch | Should Be $true
        (Get-Content (Join-Path $script:RepoRoot 'src\checks\Support.Collect.ps1') -Raw) | Should Match 'InsiderBranch\s+= Get-ValueOrNull \$branch'
    }
    It 'OneDrive: an account without a folder adds nothing to the list of folders' {
        Mock Get-OneDriveAccounts { [pscustomobject]@{ Kind = 'business'; SignedIn = $false; Path = Get-ValueOrNull $(if ($false) { 'x' }) } }
        Mock Get-UserProfilePath { $null }
        Mock Get-UserShellFolder { $null }
        @(Get-UserPersonalFolders -User ([pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-4'; IsProcessUser = $false; Hive = 'HKCU:' }) | Where-Object { $null -eq $_ }).Count | Should Be 0
    }
}

Describe 'Round trip: every collector on this PC' {
    Mock Update-HeaderDisks { }
    Mock Update-HeaderNetwork { }
    $savedFacts = $script:CheckFacts
    $script:CheckFacts = @{}
    $script:WorkerPool = [RunspaceFactory]::CreateRunspacePool(1, 1)
    $script:WorkerPool.Open()
    foreach ($check in @($script:CheckRegistry)) {
        # the same way a scan runs it, in a dedicated runspace
        $parameters = Get-BackgroundParameters -Background $check.Background
        # driver updates: only what Windows already knows (WUA offline search) - no test goes to the network
        if ($check.Id -eq 'driverupdates') { $parameters = @{ Online = $false } }
        $job = Start-BackgroundJob -Dedicated -Files $check.Background.Files -Command $check.Background.Command -Parameters $parameters
        $deadline = [Diagnostics.Stopwatch]::StartNew()
        while (-not $job.Handle.IsCompleted -and $deadline.ElapsedMilliseconds -lt ($check.TimeoutMs + 30000)) { Start-Sleep -Milliseconds 50 }
        $facts = if ($job.Handle.IsCompleted) { Receive-BackgroundJob -Job $job }
        $copy = if ($facts) { Invoke-RoundTrip $facts }
        $script:CheckFacts[$check.Id] = $facts

        It "$($check.Id): returns facts" { $null -ne $facts | Should Be $true }
        It "$($check.Id): nothing turns into an empty object" { @(Get-EmptyObjectPaths $copy) -join ', ' | Should Be '' }
        It "$($check.Id): no value is lost or changed" {
            $difference = @(Compare-Object @(Get-FactLines $facts) @(Get-FactLines $copy) | ForEach-Object { $_.SideIndicator + ' ' + $_.InputObject })
            ($difference | Select-Object -First 5) -join ' ## ' | Should Be ''
        }
        It "$($check.Id): the cards from the copy are the same, without an error" {
            $print = { param($Results) @($Results | Where-Object { $_ } | ForEach-Object { '{0}|{1}|{2}|{3}|{4}|{5}' -f $_.Id, $_.Severity, $_.TextKey, (Get-ResultText $_ 'title'), (Get-ResultText $_ 'summary'), (Get-ResultText $_ 'details') }) | Sort-Object }
            $original = @(& $print @(& $check.Evaluate $facts))
            $fromCopy = @(& $print @(& $check.Evaluate $copy))
            $original.Count | Should BeGreaterThan 0
            ($fromCopy -join "`n") | Should BeExactly ($original -join "`n")
        }
    }
    It 'all checks of the registry were covered' { @($script:CheckRegistry).Count | Should Be 24 }
    $script:WorkerPool.Close()
    $script:CheckFacts = $savedFacts
}
