<#
    ALLOWLIST - Office fixes and tools. All need your decision; none is in "Fix all safe issues".
    Texts: src\lang\*.json under fixes.<Id>.
      clearTeamsCache    asks to close Teams if it runs, closes it (this session only), then empties ONLY the
                         Teams cache folders the user ticked (Get-TeamsCacheRoots in Fix.Run.ps1). Logs the
                         size freed. Chats, files and settings on the server are not affected.
      outlookSafeMode    tool: outlook.exe /safe (add-ins off), started WITHOUT Administrator rights
#>

# ============================================================================
#  Decisions (pure)
# ============================================================================
# The question asked before the cache is cleared, or $null when Teams is not running.
function Get-TeamsCloseQuestion {
    param([bool]$Running)
    if ($Running) { @{ Key = 'fixes.clearTeamsCache.ask'; Log = 'Teams was running; user agreed to close it'; LogNo = 'Teams is running and the user chose not to close it' } }
}

# Size freed = measured before (ticked caches) - what the re-check still finds. Names no path.
function Get-TeamsCacheSummary {
    param([Parameter(Mandatory)]$Context, $After = $(if ($script:CheckFacts) { $script:CheckFacts['office'] }))
    $chosen = @($Context.Chosen)
    $before = [double]0; $left = [double]0
    foreach ($kind in $chosen) { if ($Context.Sizes) { $before += [double]$Context.Sizes.$kind } }
    if ($After -and $After.Teams) {
        if ($chosen -contains 'newTeams') { $left += [double]$After.Teams.NewCacheBytes }
        if ($chosen -contains 'classicTeams') { $left += [double]$After.Teams.ClassicCacheBytes }
    }
    $freed = [math]::Max([double]0, $before - $left)
    $closeStep = @($Context.Run.Steps)[0]
    $notClosed = $closeStep -and ($closeStep.Error -or $closeStep.TimedOut -or $closeStep.ExitCode -ne 0)
    $deleteSteps = @(@($Context.Run.Steps) | Select-Object -Skip 1 | Where-Object { $_ })
    $deleteFailed = @($deleteSteps | Where-Object { $_.Skipped -or $_.Error -or $_.TimedOut -or ($null -ne $_.ExitCode -and $_.ExitCode -ne 0) }).Count -gt 0
    if (-not $notClosed -and -not ($After -and $After.Teams)) {
        return @{ Key = 'fix.summaryNotVerified'; Arguments = @{}; Notes = @(); Log = 'result not verified: the cache may be deleted in part, the size freed is not known' }
    }
    if (-not $notClosed) {
        $partly = $deleteFailed -or @($deleteSteps | Where-Object { $_.Data -and $_.Data.Partial }).Count
        $nothing = [math]::Round($freed / 1MB) -le 0
        $result = if ($nothing -and $deleteFailed) { 'failed' } elseif ($partly) { if ($nothing) { 'partialNoGain' } else { 'partial' } } elseif ($nothing) { 'noGain' }
        if ($result) {
            $gain = [math]::Round($freed / 1MB).ToString([Globalization.CultureInfo]::InvariantCulture)
            return @{
                Key       = "fixes.clearTeamsCache.result.$result"
                Arguments = @{ freed = (Format-OfficeSize -Bytes $freed); left = (Format-OfficeSize -Bytes $left) }
                Notes     = @(if ($deleteFailed) { $script:FixFailureTexts[(Get-FixFailureReason -Run $Context.Run)][1] })
                Log       = $(switch ($result) { 'failed' { 'FAILED, cache not cleared' } 'partial' { "PARTLY cleared, $gain MB less" } 'partialNoGain' { 'PARTLY cleared, no smaller' } default { 'cleanup ended, the cache is no smaller' } })
            }
        }
    }
    @{
        Key       = $(if ($notClosed) { 'fixes.clearTeamsCache.result.notClosed' } else { 'fixes.clearTeamsCache.result.done' })
        Arguments = @{ freed = (Format-OfficeSize -Bytes $freed); left = (Format-OfficeSize -Bytes $left) }
        Notes     = $(if ($notClosed) { @() } else { @('fixes.clearTeamsCache.result.signIn') })
        Log       = $(if ($notClosed) { 'Teams could not be closed; nothing deleted' }
                      else { 'freed {0} MB ({1}); {2} MB left in use' -f [math]::Round($freed / 1MB).ToString([Globalization.CultureInfo]::InvariantCulture), ($chosen -join ', '), [math]::Round($left / 1MB).ToString([Globalization.CultureInfo]::InvariantCulture) })
    }
}

# ============================================================================
#  Quick facts (UI thread, milliseconds)
# ============================================================================
# Same names and session rule as Stop-TeamsProcesses in Fix.Run.ps1.
function Test-TeamsRunning {
    $session = (Get-Process -Id $PID).SessionId
    [bool](@(Get-Process -Name 'ms-teams', 'Teams' -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session }).Count)
}

# The last scan knows it for the user at the screen; before a scan, this account's own folders decide.
function Test-TeamsInstalledHere {
    $teams = if ($script:CheckFacts -and $script:CheckFacts['office']) { $script:CheckFacts['office'].Teams } else { $null }
    if ($teams) { return [bool]($teams.New -or $teams.Classic -or $teams.NewCacheBytes -or $teams.ClassicCacheBytes) }
    (Test-Path -LiteralPath (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Packages\MSTeams_8wekyb3d8bbwe')) -or
    (Test-Path -LiteralPath (Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Microsoft\Teams'))
}

function Test-OutlookClassicInstalled {
    Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\OUTLOOK.EXE'
}

function Get-OutlookSafeModeProblems {
    param([bool]$Running)
    if ($Running) { @('fixes.outlookSafeMode.precheck.running') }
}

# ============================================================================
#  The fixes
# ============================================================================
New-FixDefinition -Id 'clearTeamsCache' -Tier 'pro' -Reversal deletes -CheckId 'office' -Risk low -NeedsAdmin `
    -ExpectedMs 15000 -TimeoutMs 300000 -NoteKey 'fixes.clearTeamsCache.note' `
    -Items @('newTeams', 'classicTeams') -MeasureCommand 'Measure-TeamsCache' `
    -Steps @(
        @{ Action = 'Stop-TeamsProcesses' }
        @{ Item = 'newTeams'; Action = 'Clear-TeamsCache'; Arguments = @{ Kind = 'newTeams' }; RequiresPrevious = $true }
        @{ Item = 'classicTeams'; Action = 'Clear-TeamsCache'; Arguments = @{ Kind = 'classicTeams' }; RequiresPrevious = $true }
    ) `
    -OfferedFor @('offTeamsCacheLarge') -AvailableWhen { Test-TeamsInstalledHere } `
    -Ask { Get-TeamsCloseQuestion -Running (Test-TeamsRunning) } `
    -Summarize { param($Context, $Results) Get-TeamsCacheSummary -Context $Context }

New-FixDefinition -Id 'outlookSafeMode' -Tier 'filler' -Kind Open -CheckId 'office' -ExpectedMs 3000 -TimeoutMs 30000 `
    -Steps @(@{ Action = 'Start-OutlookSafeMode' }) `
    -OfferedFor @('offAddinsDisabled') -AnySeverity -AvailableWhen { Test-OutlookClassicInstalled } `
    -PreCheck { Get-OutlookSafeModeProblems -Running ([bool]@(Get-Process -Name 'OUTLOOK' -ErrorAction SilentlyContinue).Count) }
