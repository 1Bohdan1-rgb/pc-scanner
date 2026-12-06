. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
foreach ($file in 'checks\Stability.Collect.ps1', 'checks\Hardware.Collect.ps1', 'checks\Disk.Collect.ps1', 'checks\Drivers.Collect.ps1', 'guardian\Guardian.Collect.ps1') {
    . (Join-Path $script:RepoRoot "src\$file")
}

# The guardian, stage 3b: early thresholds (the first sign is yellow, the last one red), Windows' own verdicts before any
# number of ours, and the trend (a metric that gets worse is told before its threshold). Every fact and every time is a
# fake: nothing is read from or changed on this PC.

$script:E0 = Get-Date '2026-11-25 08:00'

function New-EarlyConfig {
    param([hashtable]$Change = @{})
    $base = Get-GuardianConfig
    $config = @{}
    foreach ($level in $base.Keys) { if ($base[$level] -is [hashtable]) { $copy = @{}; foreach ($k in $base[$level].Keys) { $copy[$k] = $base[$level][$k] }; $config[$level] = $copy } else { $config[$level] = $base[$level] } }
    $config.enabled = $true
    foreach ($path in $Change.Keys) { $level, $name = $path -split '\.', 2; $config[$level][$name] = $Change[$path] }
    $config
}

function New-EarlyVolume { param([string]$Drive = 'C:', [double]$Free = 200, [double]$Size = 500) [pscustomobject]@{ drive = $Drive; freeGB = $Free; sizeGB = $Size; freePercent = 100 * $Free / $Size; kind = 'data' } }
function New-EarlyDisk {
    param([string]$Id = '0', [string]$Health = 'Healthy', [string]$Status = 'OK', $Wear = 5, $Temperature = 40, $TemperatureMax = $null, [string]$MediaType = 'SSD')
    [pscustomobject]@{ Id = $Id; Name = "Disk $Id"; Health = $Health; Status = $Status; MediaType = $MediaType; Wear = $Wear; Temperature = $Temperature; TemperatureMax = $TemperatureMax; External = $false }
}
function New-EarlySmart { param($Reallocated = 0, $Pending = 0, $Offline = 0, [bool]$Predict = $false) [pscustomobject]@{ Instance = 'IDE\Disk_0'; PredictFailure = $Predict; Reallocated = $Reallocated; Pending = $Pending; Offline = $Offline } }

function New-EarlyFacts {
    param([object[]]$Volumes = @(New-EarlyVolume), [object[]]$Disks = @(New-EarlyDisk), [object[]]$Smart = @(), [string]$SmartError = $null, [object[]]$Whea = @(), [string[]]$Unread = @(), $ReadAt = $script:E0)
    [pscustomobject]@{
        ReadAt = $ReadAt
        Volumes = $(if ($Unread -contains 'volumes') { $null } else { , @($Volumes) }); VolumesError = $(if ($Unread -contains 'volumes') { 'x' } else { $null })
        Disks = $(if ($Unread -contains 'disks') { $null } else { , @($Disks) }); DisksError = $(if ($Unread -contains 'disks') { 'x' } else { $null })
        Smart = @($Smart); SmartError = $SmartError
        Devices = @(); DevicesError = $null; Whea = @($Whea); WheaError = $null
    }
}

function Get-EarlySignals { param($Facts, $Config = (New-EarlyConfig)) ConvertTo-GuardianEmergencySignals -Facts $Facts -Config $Config }
function Get-EarlyFinding { param($Facts, [string]$Key, $Config = (New-EarlyConfig)) @((Get-EarlySignals $Facts $Config).Findings | Where-Object { $_.Key -eq $Key })[0] }
function Get-EarlyColor { param($Facts, [string]$Key, $Config = (New-EarlyConfig)) $f = Get-EarlyFinding $Facts $Key $Config; if ($f) { $f.Color } else { 'green' } }

# A history of one metric: values one hour apart, ending at -End.
function New-EarlySamples {
    param([double[]]$Values, [datetime]$End = $script:E0, [double]$StepHours = 1)
    $n = $Values.Count
    for ($i = 0; $i -lt $n; $i++) { [ordered]@{ At = $End.AddHours(-($n - 1 - $i) * $StepHours); Value = $Values[$i] } }
}

Describe 'Guardian 3b: Windows'' and the disk''s own verdict first' {
    It 'HealthStatus: Healthy = green, Warning = yellow, Unhealthy = red' {
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Health 'Healthy')) 'diskRisk:0' | Should Be 'green'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Health 'Warning')) 'diskRisk:0' | Should Be 'yellow'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Health 'Unhealthy')) 'diskRisk:0' | Should Be 'red'
    }
    It 'Windows'' "Predictive Failure" status and the SMART predictive-failure flag = red' {
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Status 'Predictive Failure')) 'diskRisk:0' | Should Be 'red'
        $smart = Get-EarlyFinding (New-EarlyFacts -Smart @(New-EarlySmart -Predict $true)) ('smart:' + (Get-GuardianKeyHash -Text 'IDE\Disk_0'))
        $smart.Color | Should Be 'red'
        $smart.Reasons -contains 'reason.smartPredict' | Should Be $true
    }
    It 'WHEA: corrected errors = yellow (a burst too), a fatal one (18) = red' {
        Get-EarlyColor (New-EarlyFacts -Whea @([pscustomobject]@{ Time = $script:E0.AddHours(-1); Id = 19 })) 'whea' | Should Be 'yellow'
        $burst = @(1..6 | ForEach-Object { [pscustomobject]@{ Time = $script:E0.AddHours(-1); Id = 47 } })
        Get-EarlyColor (New-EarlyFacts -Whea $burst) 'whea' | Should Be 'yellow'
        Get-EarlyColor (New-EarlyFacts -Whea @([pscustomobject]@{ Time = $script:E0.AddHours(-1); Id = 19 }, [pscustomobject]@{ Time = $script:E0.AddHours(-1); Id = 18 })) 'whea' | Should Be 'red'
    }
    It 'the tray: red only for a red finding; a yellow one keeps it yellow - the colour is the finding''s, not its level''s' {
        $yellow = Invoke-GuardianDecision -Now $script:E0 -State (New-GuardianState) -Emergency (Get-EarlySignals (New-EarlyFacts -Disks @(New-EarlyDisk -Health 'Warning'))) -Config (New-EarlyConfig)
        (Get-GuardianTrayStatus -State $yellow.State -Now $script:E0 -Config (New-EarlyConfig)).Color | Should Be 'yellow'
        $red = Invoke-GuardianDecision -Now $script:E0 -State (New-GuardianState) -Emergency (Get-EarlySignals (New-EarlyFacts -Disks @(New-EarlyDisk -Health 'Unhealthy'))) -Config (New-EarlyConfig)
        (Get-GuardianTrayStatus -State $red.State -Now $script:E0 -Config (New-EarlyConfig)).Color | Should Be 'red'
        # a daily finding can be red too (by its own threshold): the battery
        $state = New-GuardianState
        $state.Active.daily = @(New-GuardianFinding -Key 'battery' -Level daily -Kind batteryOld -Rank 3 -Source battery)
        $state.LastEmergencyAt = $script:E0
        (Get-GuardianTrayStatus -State $state -Now $script:E0 -Config (New-EarlyConfig)).Color | Should Be 'red'
    }
    It 'yellow then red: told again (worse); a finding of an older state without a colour keeps its rank''s colour' {
        $first = Invoke-GuardianDecision -Now $script:E0 -State (New-GuardianState) -Emergency (Get-EarlySignals (New-EarlyFacts -Disks @(New-EarlyDisk -Health 'Warning'))) -Config (New-EarlyConfig)
        $worse = Invoke-GuardianDecision -Now $script:E0.AddMinutes(5) -State $first.State -Emergency (Get-EarlySignals (New-EarlyFacts -Disks @(New-EarlyDisk -Health 'Unhealthy'))) -Config (New-EarlyConfig)
        @($worse.Notifications).Count | Should Be 1
        $worse.Notifications[0].Worsened | Should Be $true
        Get-GuardianFindingColor ([ordered]@{ Key = 'old'; Rank = 3 }) | Should Be 'red'
        Get-GuardianFindingColor ([ordered]@{ Key = 'old'; Rank = 1 }) | Should Be 'yellow'
    }
}

Describe 'Guardian 3b: the early thresholds - the first sign, not the fatal one' {
    It 'free space: over 15 % (and over disk.warningFreeGB) green; under 15 % yellow; under disk.warningFreeGB yellow; under disk.criticalFreeGB red' {
        Get-EarlyColor (New-EarlyFacts -Volumes @(New-EarlyVolume -Free 100 -Size 500)) 'diskFull:C:' | Should Be 'green'          # 20 %
        Get-EarlyColor (New-EarlyFacts -Volumes @(New-EarlyVolume -Free 60 -Size 500)) 'diskFull:C:' | Should Be 'yellow'         # 12 %
        Get-EarlyColor (New-EarlyFacts -Volumes @(New-EarlyVolume -Free 20 -Size 100)) 'diskFull:C:' | Should Be 'yellow'         # 20 %, but under 25 GB
        Get-EarlyColor (New-EarlyFacts -Volumes @(New-EarlyVolume -Free 9 -Size 500)) 'diskFull:C:' | Should Be 'red'
        (Get-EarlyFinding (New-EarlyFacts -Volumes @(New-EarlyVolume -Free 60 -Size 500)) 'diskFull:C:').Kind | Should Be 'diskLow'
        (Get-EarlyFinding (New-EarlyFacts -Volumes @(New-EarlyVolume -Free 9 -Size 500)) 'diskFull:C:').Kind | Should Be 'diskFull'
    }
    It 'SMART sectors: 0 green; any reallocated / pending / offline sector yellow (an early sign - and yet: back up now)' {
        $key = 'smart:' + (Get-GuardianKeyHash -Text 'IDE\Disk_0')
        Get-EarlyColor (New-EarlyFacts -Smart @(New-EarlySmart)) $key | Should Be 'green'
        foreach ($smart in (New-EarlySmart -Reallocated 1), (New-EarlySmart -Pending 1), (New-EarlySmart -Offline 2)) {
            $finding = Get-EarlyFinding (New-EarlyFacts -Smart @($smart)) $key
            $finding.Color | Should Be 'yellow'
            $finding.Action | Should Be 'backup'
        }
    }
    It 'SSD wear (NVMe Percentage Used): under 80 green, 80-95 yellow, 95 and more red' {
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Wear 79)) 'diskRisk:0' | Should Be 'green'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Wear 80)) 'diskRisk:0' | Should Be 'yellow'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Wear 94)) 'diskRisk:0' | Should Be 'yellow'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Wear 95)) 'diskRisk:0' | Should Be 'red'
    }
    It 'disk temperature: the disk''s own limit when it reports one (red at it, yellow 10 below); else 70 / 80' {
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Temperature 59 -TemperatureMax 70)) 'overheat:0' | Should Be 'green'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Temperature 60 -TemperatureMax 70)) 'overheat:0' | Should Be 'yellow'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Temperature 70 -TemperatureMax 70)) 'overheat:0' | Should Be 'red'
        (Get-EarlyFinding (New-EarlyFacts -Disks @(New-EarlyDisk -Temperature 60 -TemperatureMax 70)) 'overheat:0').Args.limit | Should Be 70
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Temperature 69)) 'overheat:0' | Should Be 'green'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Temperature 70)) 'overheat:0' | Should Be 'yellow'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Temperature 80)) 'overheat:0' | Should Be 'red'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Temperature 75 -TemperatureMax 0)) 'overheat:0' | Should Be 'yellow'      # 0 = no limit told
    }
    It 'battery wear: under 20 % green, 20-40 % yellow, over 40 % red (from the scan''s own battery facts: wear = 100 - health)' {
        $battery = { param($Health) @((ConvertTo-GuardianDailySignals -BatteryFacts ([pscustomobject]@{ Present = $true; Health = $Health; FullWh = 40; DesignWh = 50; Error = $null }) -Config (New-EarlyConfig)).Findings | Where-Object Key -eq 'battery')[0] }
        & $battery 81 | Should Be $null
        (& $battery 80).Color | Should Be 'yellow'
        (& $battery 60).Color | Should Be 'yellow'
        (& $battery 59).Color | Should Be 'red'
        (& $battery 59).Kind | Should Be 'batteryOld'
        (& $battery 59).Args.wear | Should Be 41
    }
}

Describe 'Guardian 3b: the values come from the config' {
    It 'every early value is in thresholds.json with a "reason"; the hardware-dependent ones say "to confirm"' {
        $json = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\config\thresholds.json') -Raw -Encoding UTF8 | ConvertFrom-Json).guardian
        $early = @{ emergency = @('diskFreeYellowPercent', 'wearRedPercent', 'badSectors', 'diskTemperatureRedC', 'temperatureMarginC'); daily = @('batteryWearYellowPercent', 'batteryWearRedPercent')
            shared = @('diskFreeRedGB', 'diskFreeYellowGB', 'wearYellowPercent', 'diskTemperatureYellowC'); trend = @('samples', 'sampleMinutes', 'minSamples', 'minSpanHours', 'horizonDays', 'temperatureRiseC') }
        foreach ($level in $early.Keys) { foreach ($name in $early[$level]) { if (-not $json.$level.$name.reason) { throw "no reason: guardian.$level.$name" } } }
        foreach ($path in 'emergency.wearRedPercent', 'emergency.diskTemperatureRedC', 'emergency.temperatureMarginC', 'daily.batteryWearYellowPercent', 'daily.batteryWearRedPercent', 'shared.wearYellowPercent', 'shared.diskTemperatureYellowC', 'trend.temperatureRiseC') {
            $level, $name = $path -split '\.'
            $json.$level.$name.status | Should Be 'to confirm'
        }
    }
    It 'the scan''s own disk thresholds are used by name - one number for both, not a copy' {
        $config = Get-GuardianConfig
        $config.shared.diskFreeRedGB | Should Be 'disk.criticalFreeGB'
        $config.emergency.diskFreeRedGB | Should Be (Get-Threshold 'disk.criticalFreeGB')
        $config.emergency.diskFreeYellowGB | Should Be (Get-Threshold 'disk.warningFreeGB')
        $config.emergency.wearYellowPercent | Should Be (Get-Threshold 'disk.wearWarningPercent')
        $config.emergency.diskTemperatureYellowC | Should Be (Get-Threshold 'disk.temperatureWarningC')
        Test-GuardianConfigValue -Name 'diskFreeRedGB' -Default 'disk.criticalFreeGB' -Value 'disk.nonsense' | Should Be $null
        Test-GuardianConfigValue -Name 'diskFreeRedGB' -Default 'disk.criticalFreeGB' -Value 'disk.warningFreeGB' | Should Be 'disk.warningFreeGB'
    }
    It 'another value in the config = another colour (nothing is fixed in the code)' {
        $facts = New-EarlyFacts -Volumes @(New-EarlyVolume -Free 100 -Size 500)                            # 20 % free
        Get-EarlyColor $facts 'diskFull:C:' | Should Be 'green'
        Get-EarlyColor $facts 'diskFull:C:' (New-EarlyConfig -Change @{ 'emergency.diskFreeYellowPercent' = 25 }) | Should Be 'yellow'
        Get-EarlyColor $facts 'diskFull:C:' (New-EarlyConfig -Change @{ 'emergency.diskFreeRedGB' = 150 }) | Should Be 'red'
        Get-EarlyColor (New-EarlyFacts -Disks @(New-EarlyDisk -Wear 85)) 'diskRisk:0' (New-EarlyConfig -Change @{ 'emergency.wearRedPercent' = 85 }) | Should Be 'red'
        $battery = ConvertTo-GuardianDailySignals -BatteryFacts ([pscustomobject]@{ Present = $true; Health = 85; FullWh = 40; DesignWh = 50 }) -Config (New-EarlyConfig -Change @{ 'daily.batteryWearYellowPercent' = 10 })
        @($battery.Findings).Count | Should Be 1
    }
}

Describe 'Guardian 3b: the shared values follow the scan''s file' {
    $original = $script:Paths.Thresholds
    $temp = Join-Path $script:TestTemp 'thresholds-early.json'
    try {
        It 'disk.criticalFreeGB changed in thresholds.json: the guardian''s red changes with it' {
            $text = (Get-Content -LiteralPath $original -Raw -Encoding UTF8)
            $json = $text | ConvertFrom-Json
            $now = [string]$json.disk.criticalFreeGB.value
            $text = [regex]::Replace($text, '("criticalFreeGB":\s*\{\s*"value":\s*)' + [regex]::Escape($now), '${1}12')
            Set-Content -LiteralPath $temp -Value $text -Encoding UTF8
            $script:Paths.Thresholds = $temp
            Import-Thresholds
            (Get-GuardianConfig).emergency.diskFreeRedGB | Should Be 12
        }
    }
    finally {
        $script:Paths.Thresholds = $original
        Import-Thresholds
        Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue
    }
}

Describe 'Guardian 3b: not read = "Not checked", never red' {
    It 'SMART not readable: "unread", no finding; no SMART on this disk (NVMe): "none"' {
        $signals = Get-EarlySignals (New-EarlyFacts -SmartError 'Access denied')
        $signals.Sources.smart | Should Be 'unread'
        @($signals.Findings).Count | Should Be 0
        (Get-EarlySignals (New-EarlyFacts)).Sources.smart | Should Be 'none'
    }
    It 'an SSD that does not report its wear: "unread", nothing claimed; only HDDs: "none"' {
        $signals = Get-EarlySignals (New-EarlyFacts -Disks @(New-EarlyDisk -Wear $null -MediaType 'SSD'))
        $signals.Sources.wear | Should Be 'unread'
        @($signals.Findings).Count | Should Be 0
        (Get-EarlySignals (New-EarlyFacts -Disks @(New-EarlyDisk -Wear $null -MediaType 'HDD'))).Sources.wear | Should Be 'none'
    }
    It 'a disk whose reliability counters cannot be read (not Administrator): temperature and wear "unread", not "none"' {
        $disk = New-EarlyDisk -Wear $null -Temperature $null
        $disk | Add-Member -NotePropertyName Counters -NotePropertyValue $false
        $signals = Get-EarlySignals (New-EarlyFacts -Disks @($disk))
        $signals.Sources.temperature | Should Be 'unread'
        $signals.Sources.wear | Should Be 'unread'
        $signals.Sources.diskHealth | Should Be 'ok'                     # Windows' own verdict was still read
        $read = New-EarlyDisk -Wear 3 -Temperature $null -MediaType 'HDD'
        $read | Add-Member -NotePropertyName Counters -NotePropertyValue $true
        (Get-EarlySignals (New-EarlyFacts -Disks @($read))).Sources.temperature | Should Be 'none'
    }
    It 'disks not readable: health, wear and temperature all "unread" - and the tray never red for it' {
        $signals = Get-EarlySignals (New-EarlyFacts -Unread @('disks'))
        ($signals.Sources.diskHealth, $signals.Sources.wear, $signals.Sources.temperature) -join ',' | Should Be 'unread,unread,unread'
        $result = Invoke-GuardianDecision -Now $script:E0 -State (New-GuardianState) -Emergency $signals -Config (New-EarlyConfig)
        (Get-GuardianTrayStatus -State $result.State -Now $script:E0 -Config (New-EarlyConfig)).Color | Should Not Be 'red'
    }
    It 'the battery: not readable = "unread", no battery (a desktop, a UPS) = "none", not read at all = "unread" - never a finding' {
        $daily = { param($Facts) ConvertTo-GuardianDailySignals -BatteryFacts $Facts -Config (New-EarlyConfig) }
        $unread = & $daily ([pscustomobject]@{ Present = $true; Health = $null; Error = 'Design capacity not reported' })
        $unread.Sources.battery | Should Be 'unread'
        @($unread.Findings).Count | Should Be 0
        (& $daily ([pscustomobject]@{ Present = $false; Health = $null; Error = $null })).Sources.battery | Should Be 'none'
        (& $daily $null).Sources.battery | Should Be 'unread'
    }
    It 'the component store, when not read, is named in both languages (not the raw key guardian.source.store)' {
        (ConvertTo-GuardianDailySignals -Config (New-EarlyConfig)).Sources.store | Should Be 'unread'
        foreach ($code in 'en', 'uk') { if (-not (Import-LanguageFile -Code $code)['guardian.source.store']) { throw "${code}: guardian.source.store" } }
        try { Set-Language -Code 'uk'; Get-Text -Key 'guardian.source.store' | Should Be 'сховище компонентів' } finally { Set-Language -Code 'en' }
        Get-Text -Key 'guardian.source.store' | Should Be 'component store'
    }
    It 'driver updates, when not read, are named in both languages (not the raw key guardian.source.driverUpdates)' {
        (ConvertTo-GuardianDailySignals -Config (New-EarlyConfig)).Sources.driverUpdates | Should Be 'unread'
        try { Set-Language -Code 'uk'; Get-Text -Key 'guardian.source.driverUpdates' | Should Be 'оновлення драйверів' } finally { Set-Language -Code 'en' }
        Get-Text -Key 'guardian.source.driverUpdates' | Should Be 'driver updates'
    }
    It 'every source the guardian reads has a name in both languages' {
        $code = Get-Content (Join-Path $script:RepoRoot 'src\guardian\Guardian.ps1') -Raw
        $names = @([regex]::Matches($code, '\$sources\.(\w+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $names.Count | Should BeGreaterThan 9                                  # it did find them
        foreach ($lang in 'en', 'uk') {
            $texts = Import-LanguageFile -Code $lang
            $missing = @($names | Where-Object { -not $texts["guardian.source.$_"] })
            "${lang}: $($missing -join ',')" | Should Be "${lang}: "
        }
    }
    It 'the daily reading brings the scan''s own battery facts (its collector, not a second one)' {
        function Get-DriverUpdateFacts { $null }
        function Get-IntegrityFacts { $null }
        function Get-BatteryHealthFacts { param($ReportDir) [pscustomobject]@{ Present = $true; Health = 70; FullWh = 35; DesignWh = 50; Error = $null; Dir = $ReportDir } }
        $facts = Get-GuardianDailyFacts -ReportDir 'X:\reports'
        $facts.Battery.Health | Should Be 70
        $facts.Battery.Dir | Should Be 'X:\reports'
        (Get-GuardianCollectFiles -Level daily | ForEach-Object { Split-Path -Leaf $_ }) -contains 'Battery.Collect.ps1' | Should Be $true
    }
}

Describe 'Guardian 3b: the trend - worse over time is told before the threshold' {
    It 'bad sectors that grow: yellow "heading for a failure"' {
        $trend = Get-GuardianTrend -Samples @(New-EarlySamples 2, 2, 3, 3, 5, 6, 8) -Kind sectors          # 7 readings over 6 h -Config (New-EarlyConfig)
        $trend.From | Should Be 2
        $trend.To | Should Be 8
    }
    It 'free space falling towards the red threshold: yellow, with the days left at this pace' {
        # 60 -> 39 GB over 7 hours: 3 GB an hour, 29 GB above the red 10 GB: about 10 hours
        $trend = Get-GuardianTrend -Samples @(New-EarlySamples 60, 57, 54, 51, 48, 45, 42, 39) -Kind space -Red 10 -Config (New-EarlyConfig)
        $trend.Days | Should Be 1
        # slower: 1 GB a day from 200 GB would take months - not within 7 days: no trend
        Get-GuardianTrend -Samples @(New-EarlySamples 200, 199.96, 199.92, 199.88, 199.84, 199.8, 199.76) -Kind space -Red 10 -Config (New-EarlyConfig) | Should Be $null
    }
    It 'disk temperature: the BASELINE creeping up is a trend; a busy afternoon after a quiet morning is not' {
        $creep = Get-GuardianTrend -Samples @(New-EarlySamples 35, 38, 36, 40, 44, 46, 45, 48) -Kind temperature -Red 70 -Config (New-EarlyConfig)
        $creep.From | Should Be 35
        $creep.To | Should Be 44
        # load cycles: peaks come and go, the lows stay low
        Get-GuardianTrend -Samples @(New-EarlySamples 35, 55, 36, 58, 35, 57, 36, 56) -Kind temperature -Red 70 -Config (New-EarlyConfig) | Should Be $null
    }
    It 'stable values: no trend' {
        Get-GuardianTrend -Samples @(New-EarlySamples 4, 4, 4, 4, 4, 4) -Kind sectors -Config (New-EarlyConfig) | Should Be $null
        Get-GuardianTrend -Samples @(New-EarlySamples 120, 120, 120.2, 119.9, 120, 120.1) -Kind space -Red 10 -Config (New-EarlyConfig) | Should Be $null
        Get-GuardianTrend -Samples @(New-EarlySamples 41, 42, 41, 42, 41, 42) -Kind temperature -Red 70 -Config (New-EarlyConfig) | Should Be $null
    }
    It 'too little data: fewer than trend.minSamples readings, or spread over less than trend.minSpanHours - no conclusion' {
        Get-GuardianTrend -Samples @(New-EarlySamples 2, 9, 30) -Kind sectors -Config (New-EarlyConfig) | Should Be $null                 # 3 < 4
        Get-GuardianTrend -Samples @(New-EarlySamples 2, 4, 6, 9 -StepHours 0.5) -Kind sectors -Config (New-EarlyConfig) | Should Be $null   # 1.5 h < 6 h
        Get-GuardianTrend -Samples @() -Kind space -Red 10 -Config (New-EarlyConfig) | Should Be $null
        # the same readings with the minimum lowered in the config: now it is enough
        (Get-GuardianTrend -Samples @(New-EarlySamples 2, 9, 30) -Kind sectors -Config (New-EarlyConfig -Change @{ 'trend.minSamples' = 3; 'trend.minSpanHours' = 1 })).To | Should Be 30
    }
    It 'already at its red threshold: the threshold says it, not the trend' {
        Get-GuardianTrend -Samples @(New-EarlySamples 30, 25, 20, 15, 12, 9) -Kind space -Red 10 -Config (New-EarlyConfig) | Should Be $null
        Get-GuardianTrend -Samples @(New-EarlySamples 50, 55, 60, 66, 70, 72) -Kind temperature -Red 70 -Config (New-EarlyConfig) | Should Be $null
    }
}

Describe 'Guardian 3b: the history - real readings only, kept in the state' {
    It 'one reading per trend.sampleMinutes joins; the oldest drop out after trend.samples' {
        $config = New-EarlyConfig -Change @{ 'trend.samples' = 3 }
        $metric = New-GuardianMetric -Key 'space:C:' -Kind space -Subject 'diskFull:C:' -Name 'C:' -Value 100 -Source diskSpace -Red 10
        $history = [ordered]@{}
        foreach ($minutes in 0, 5, 30, 60, 120, 180) { $history = Update-GuardianHistory -History $history -Metrics @($metric) -Now $script:E0.AddMinutes($minutes) -Config $config }
        $times = @($history['space:C:'].Samples | ForEach-Object { ($_.At - $script:E0).TotalMinutes })
        ($times -join ',') | Should Be '60,120,180'
    }
    It 'a source not read adds nothing (no guessed value); a metric not read for trend.horizonDays is dropped' {
        $signals = Get-EarlySignals (New-EarlyFacts -Unread @('volumes', 'disks'))
        @($signals.Metrics).Count | Should Be 0
        $metric = New-GuardianMetric -Key 'space:C:' -Kind space -Subject 'diskFull:C:' -Name 'C:' -Value 100 -Source diskSpace -Red 10
        $history = Update-GuardianHistory -History ([ordered]@{}) -Metrics @($metric) -Now $script:E0 -Config (New-EarlyConfig)
        $later = Update-GuardianHistory -History $history -Metrics @() -Now $script:E0.AddDays(8) -Config (New-EarlyConfig)
        $later.Contains('space:C:') | Should Be $false
    }
    It 'the read metrics: free space per data drive, bad sectors per SMART disk, temperature per disk' {
        $facts = New-EarlyFacts -Smart @(New-EarlySmart -Reallocated 3) -Disks @(New-EarlyDisk -Temperature 41)
        (@((Get-EarlySignals $facts).Metrics | ForEach-Object { '{0}={1}' -f $_.Key.Split(':')[0], $_.Value }) -join ',') | Should Be 'space=200,temperature=41,sectors=3'
    }
    It 'saved and read back: the same history, the same file' {
        $state = New-GuardianState
        $state.History = Update-GuardianHistory -History ([ordered]@{}) -Metrics @(New-GuardianMetric -Key 'space:C:' -Kind space -Subject 'diskFull:C:' -Name 'C:' -Value 99.5 -Source diskSpace -Red 10) -Now $script:E0 -Config (New-EarlyConfig)
        $path = Join-Path $TestDrive 'early-state.json'
        Save-GuardianState -State $state -Path $path
        $back = Read-GuardianState -Path $path
        $back.History['space:C:'].Samples[0].At | Should Be $script:E0
        $back.History['space:C:'].Samples[0].Value | Should Be 99.5
        $first = [IO.File]::ReadAllText($path)
        Save-GuardianState -State $back -Path $path
        [IO.File]::ReadAllText($path) | Should BeExactly $first
    }
}

Describe 'Guardian 3b: the trend through the engine, hour by hour' {
    It 'a drive that keeps filling: green readings, then a yellow trend BEFORE any threshold, told once' {
        $config = New-EarlyConfig
        $state = New-GuardianState
        $told = New-Object Collections.ArrayList
        # 300 GB free of 1000 (30 %: green), 5 GB less every hour
        for ($hour = 0; $hour -le 12; $hour++) {
            $free = 300 - 5 * $hour
            $result = Invoke-GuardianDecision -Now $script:E0.AddHours($hour) -State $state -Emergency (Get-EarlySignals (New-EarlyFacts -Volumes @(New-EarlyVolume -Free $free -Size 1000) -ReadAt $script:E0.AddHours($hour)) $config) -Config $config
            $state = $result.State
            foreach ($note in @($result.Notifications | Where-Object { $_.Kind -eq 'alert' })) { [void]$told.Add(('{0}h:{1}' -f $hour, $note.Key)) }
        }
        # at 6 h: 7 readings over 6 hours = enough; 270 GB at 5 GB/h reaches 10 GB in 52 h (< 7 days): told then, once
        ($told -join ',') | Should Be '6h:trend:space:C:'
        $trend = @($state.Active.emergency | Where-Object { $_.Key -eq 'trend:space:C:' })[0]
        $trend.Color | Should Be 'yellow'
        $trend.Kind | Should Be 'trendSpace'
        $trend.Args.days | Should Be 2                                    # at 12 h: 240 GB, 46 h to the red 10 GB
        (Get-GuardianTrayStatus -State $state -Now $script:E0.AddHours(12) -Config $config).Color | Should Be 'yellow'
        (Format-GuardianNotification -Notification (New-GuardianNotification -Kind alert -Level emergency -Key $trend.Key -TextKey $trend.TextKey -Arguments (ConvertTo-GuardianArgs $trend.Args))).Text | Should Match 'runs out in about 2 day'
    }
    It 'a drive that stays the same for 12 hours: nothing told, no trend' {
        $config = New-EarlyConfig
        $state = New-GuardianState
        $count = 0
        for ($hour = 0; $hour -le 12; $hour++) {
            $result = Invoke-GuardianDecision -Now $script:E0.AddHours($hour) -State $state -Emergency (Get-EarlySignals (New-EarlyFacts -Volumes @(New-EarlyVolume -Free 300 -Size 1000)) $config) -Config $config
            $state = $result.State
            $count += @($result.Notifications | Where-Object { $_.Kind -eq 'alert' }).Count
        }
        $count | Should Be 0
        @($state.History['space:C:'].Samples).Count | Should Be 13
    }
    It 'a level not read in a tick (no emergency reading): the history is not touched' {
        $config = New-EarlyConfig
        $first = Invoke-GuardianDecision -Now $script:E0 -State (New-GuardianState) -Emergency (Get-EarlySignals (New-EarlyFacts) $config) -Config $config
        $none = Invoke-GuardianDecision -Now $script:E0.AddHours(2) -State $first.State -Config $config
        @($none.State.History['space:C:'].Samples).Count | Should Be 1
    }
    It 'growing bad sectors on a disk already yellow: the trend tells that it gets WORSE (its own finding)' {
        $config = New-EarlyConfig
        $state = New-GuardianState
        $keys = New-Object Collections.ArrayList
        foreach ($step in @(@{ H = 0; S = 2 }, @{ H = 2; S = 2 }, @{ H = 4; S = 4 }, @{ H = 6; S = 7 })) {
            $result = Invoke-GuardianDecision -Now $script:E0.AddHours($step.H) -State $state -Emergency (Get-EarlySignals (New-EarlyFacts -Smart @(New-EarlySmart -Reallocated $step.S)) $config) -Config $config
            $state = $result.State
            foreach ($note in @($result.Notifications | Where-Object { $_.Kind -eq 'alert' })) { [void]$keys.Add($note.Key) }
        }
        $smartKey = 'smart:' + (Get-GuardianKeyHash -Text 'IDE\Disk_0')
        ($keys -join ',') | Should Be ($smartKey + ',trend:sectors:' + $smartKey.Substring(6))
    }
}
