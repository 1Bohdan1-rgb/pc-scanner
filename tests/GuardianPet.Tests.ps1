. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The guardian, stage 2b: the mascot. Only its logic is tested (when, which frames, where): the window itself is not
# shown by any test. Facts, time and the "show" itself are fakes.

$script:T0 = Get-Date '2026-11-24 09:00'

function New-PetConfig {
    param([hashtable]$Change = @{}, [bool]$Enabled = $true)
    $base = Get-GuardianConfig
    $config = @{}
    foreach ($level in $base.Keys) { if ($base[$level] -is [hashtable]) { $copy = @{}; foreach ($k in $base[$level].Keys) { $copy[$k] = $base[$level][$k] }; $config[$level] = $copy } else { $config[$level] = $base[$level] } }
    $config.enabled = $Enabled
    foreach ($path in $Change.Keys) { $level, $name = $path -split '\.', 2; $config[$level][$name] = $Change[$path] }
    $config
}

function New-PetFacts {
    param([double]$FreeGB = 120, [string[]]$Unread = @(), $ReadAt = $script:T0)
    [pscustomobject]@{
        ReadAt = $ReadAt; Smart = @(); SmartError = $null
        Volumes = $(if ($Unread -contains 'volumes') { $null } else { , @([pscustomobject]@{ drive = 'C:'; freeGB = $FreeGB; sizeGB = 500; freePercent = 100 * $FreeGB / 500; kind = 'data' }) })
        VolumesError = $(if ($Unread -contains 'volumes') { 'x' } else { $null })
        Disks = @([pscustomobject]@{ Id = '0'; Name = 'Disk 0'; Health = 'Healthy'; Status = 'OK'; Wear = 5; Temperature = 40; External = $false }); DisksError = $null
        Devices = @(); DevicesError = $null; Whea = @(); WheaError = $null
    }
}

# A tick through the runner; the mascot gets what the delivery gets. Returns the tick and the mascot's decision.
function Invoke-PetTick {
    param([datetime]$Now, $Facts, [string]$Path, $Config = (New-PetConfig))
    $shown = New-Object Collections.ArrayList
    $tick = Invoke-GuardianTick -Now $Now -EmergencyFacts $Facts -Config $Config -StatePath $Path -Deliver {
        param($Notifications)
        $global:PetDecision = Invoke-GuardianPetDelivery -Notifications $Notifications -State (ConvertFrom-GuardianStateJson -Json ([IO.File]::ReadAllText($Path))) -Now $Now -Config $Config -Show { param($Decision) [void]$shown.Add($Decision) }
    }
    [pscustomobject]@{ Tick = $tick; Decision = $global:PetDecision; Shown = $shown.Count }
}

Describe 'Guardian mascot: the colour -> its frames' {
    It 'green -> green_march, yellow -> yellow_wary, red -> red_alarm; nothing else' {
        Get-GuardianPetFolder -Color green | Should Be 'green_march'
        Get-GuardianPetFolder -Color yellow | Should Be 'yellow_wary'
        Get-GuardianPetFolder -Color red | Should Be 'red_alarm'
        { Get-GuardianPetFolder -Color 'grey' } | Should Throw
    }
    It 'every folder is in assets\guardian: f_000.png ... f_075.png, in order' {
        foreach ($folder in 'green_march', 'yellow_wary', 'red_alarm') {
            $frames = @(Get-GuardianPetFrames -Folder $folder)
            $frames.Count | Should Be 76
            Split-Path -Leaf $frames[0] | Should Be 'f_000.png'
            Split-Path -Leaf $frames[-1] | Should Be 'f_075.png'
        }
        @(Get-GuardianPetFrames -Folder 'nothing_here').Count | Should Be 0
    }
    It 'the frames go into the public release (tools\Export-Public.ps1 copies assets\guardian)' {
        if (-not (Test-DevFile 'tools\Export-Public.ps1')) { Set-TestInconclusive -Message 'no tools\ in this edition'; return }
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Export-Public.ps1') -Raw) | Should Match "\`$folders = @\('src', 'assets\\guardian'\)"
    }
}

Describe 'Guardian mascot: shown only with what the engine told' {
    It 'an emergency alarm: shown, red, for alarmSeconds' {
        $r = Invoke-PetTick -Now $script:T0 -Facts (New-PetFacts -FreeGB 4) -Path (Join-Path $TestDrive 'red.json')
        $r.Shown | Should Be 1
        $r.Decision.Color | Should Be 'red'
        $r.Decision.Folder | Should Be 'red_alarm'
        $r.Decision.Seconds | Should Be 60
    }
    It 'inform-once: the next tick with the same finding tells nothing - no mascot' {
        $path = Join-Path $TestDrive 'once.json'
        [void](Invoke-PetTick -Now $script:T0 -Facts (New-PetFacts -FreeGB 4) -Path $path)
        (Invoke-PetTick -Now $script:T0.AddMinutes(5) -Facts (New-PetFacts -FreeGB 4) -Path $path).Shown | Should Be 0
    }
    It 'muted: the engine tells nothing - no mascot' {
        $path = Join-Path $TestDrive 'mute.json'
        Save-GuardianState -State (Set-GuardianMute -State (New-GuardianState) -Key 'diskFull:C:') -Path $path
        (Invoke-PetTick -Now $script:T0 -Facts (New-PetFacts -FreeGB 4) -Path $path).Shown | Should Be 0
    }
    It 'nothing to tell (no event): hidden' {
        (Invoke-PetTick -Now $script:T0 -Facts (New-PetFacts) -Path (Join-Path $TestDrive 'quiet.json')).Shown | Should Be 0
        (Get-GuardianPetDecision -Notifications @() -State (New-GuardianState) -Now $script:T0 -Config (New-PetConfig)).Show | Should Be $false
        (Get-GuardianPetDecision -Notifications @(New-GuardianNotification -Kind skip -Level reassurance -Key 'reassurance' -TextKey '') -State (New-GuardianState) -Now $script:T0 -Config (New-PetConfig)).Show | Should Be $false
    }
    It '"all good" (green): only when the engine says it - at its hour, checked and clean; never at another hour' {
        $path = Join-Path $TestDrive 'green.json'
        $state = New-GuardianState
        $state.LastWeeklyAt = $script:T0
        Save-GuardianState -State $state -Path $path
        (Invoke-PetTick -Now (Get-Date '2026-11-24 09:50') -Facts (New-PetFacts) -Path $path).Shown | Should Be 0           # before 10:00: nothing
        $green = Invoke-PetTick -Now (Get-Date '2026-11-24 10:05') -Facts (New-PetFacts -ReadAt (Get-Date '2026-11-24 10:05')) -Path $path
        $green.Shown | Should Be 1
        $green.Decision.Color | Should Be 'green'
        $green.Decision.Folder | Should Be 'green_march'
        $green.Decision.Seconds | Should Be 6            # not urgent: a short visit
        (Invoke-PetTick -Now (Get-Date '2026-11-24 10:30') -Facts (New-PetFacts -ReadAt (Get-Date '2026-11-24 10:30')) -Path $path).Shown | Should Be 0    # once per slot
    }
    It 'not checked: never green - the engine''s honest "not everything was checked" comes with the yellow mascot' {
        $path = Join-Path $TestDrive 'unread.json'
        $state = New-GuardianState
        $state.LastWeeklyAt = $script:T0
        Save-GuardianState -State $state -Path $path
        $soft = Invoke-PetTick -Now (Get-Date '2026-11-24 10:05') -Facts (New-PetFacts -Unread @('volumes') -ReadAt (Get-Date '2026-11-24 10:05')) -Path $path
        @($soft.Tick.Notifications | ForEach-Object Kind) -join ',' | Should Be 'reassuranceSoft'
        $soft.Decision.Color | Should Be 'yellow'
        $soft.Decision.Folder | Should Be 'yellow_wary'
    }
    It 'a daily finding: the yellow mascot' {
        $state = New-GuardianState
        $state.LastEmergencyAt = $script:T0; foreach ($s in 'diskSpace', 'diskHealth', 'devices', 'hardware') { $state.Sources[$s] = 'ok' }
        $state.Active.daily = @(New-GuardianFinding -Key 'driverUpdates' -Level daily -Kind driverUpdates -Rank 1 -Source driverUpdates -Arguments @{ count = 1 })
        $note = New-GuardianNotification -Kind info -Level daily -Key 'driverUpdates' -TextKey 'guardian.daily.driverUpdates' -Arguments @{ count = 1 }
        (Get-GuardianPetDecision -Notifications @($note) -State $state -Now $script:T0 -Config (New-PetConfig)).Folder | Should Be 'yellow_wary'
    }
    It 'the colour is always the tray''s, from the same state (no verdict of its own)' {
        foreach ($facts in (New-PetFacts -FreeGB 4), (New-PetFacts -Unread @('volumes')), (New-PetFacts)) {
            $result = Invoke-GuardianDecision -Now $script:T0 -State (New-GuardianState) -Emergency (ConvertTo-GuardianEmergencySignals -Facts $facts -Config (New-PetConfig)) -Config (New-PetConfig)
            $note = New-GuardianNotification -Kind weekly -Level weekly -Key 'weekly' -TextKey 'guardian.weekly.clear'
            (Get-GuardianPetDecision -Notifications @($note) -State $result.State -Now $script:T0 -Config (New-PetConfig)).Color | Should Be (Get-GuardianTrayStatus -State $result.State -Now $script:T0 -Config (New-PetConfig)).Color
        }
    }
}

Describe 'Guardian mascot: off = never there' {
    It 'guardian.enabled = false: no decision to show, no window made' {
        (Get-GuardianPetDecision -Notifications @(New-GuardianNotification -Kind alert -Level emergency -Key 'x' -TextKey 'guardian.emergency.hardware') -State (New-GuardianState) -Now $script:T0 -Config (New-PetConfig -Enabled $false)).Show | Should Be $false
        Initialize-GuardianPet -Config (New-PetConfig -Enabled $false) | Should Be $false
        $script:GuardianPet | Should Be $null
    }
    It 'the guardian on, the mascot off (guardian.pet.enabled = false): tray and toasts only' {
        $config = New-PetConfig -Change @{ 'pet.enabled' = $false }
        (Get-GuardianPetDecision -Notifications @(New-GuardianNotification -Kind alert -Level emergency -Key 'x' -TextKey 'guardian.emergency.hardware') -State (New-GuardianState) -Now $script:T0 -Config $config).Show | Should Be $false
        Initialize-GuardianPet -Config $config | Should Be $false
    }
    It 'a decision not to show never reaches the window' {
        Show-GuardianPet -Decision ([pscustomobject]@{ Show = $false; Color = $null; Folder = $null; Seconds = 0 }) | Should Be $false
        $script:GuardianPet | Should Be $null
    }
    It 'the file''s own config: the guardian is off, so the mascot is too' {
        (Get-GuardianConfig).enabled | Should Be $false
        (Get-GuardianConfig).pet.framesPerSecond | Should Be 15
    }
}

Describe 'Guardian mascot: it changes no verdict' {
    It 'the notifications and the state are the same before and after the mascot' {
        $config = New-PetConfig
        $result = Invoke-GuardianDecision -Now $script:T0 -State (New-GuardianState) -Emergency (ConvertTo-GuardianEmergencySignals -Facts (New-PetFacts -FreeGB 0.5) -Config $config) -Config $config
        $notesBefore = ConvertTo-Json -InputObject @($result.Notifications) -Depth 6
        $stateBefore = ConvertTo-GuardianStateJson -State $result.State
        [void](Invoke-GuardianPetDelivery -Notifications $result.Notifications -State $result.State -Now $script:T0 -Config $config -Show { param($d) })
        (ConvertTo-Json -InputObject @($result.Notifications) -Depth 6) | Should BeExactly $notesBefore
        (ConvertTo-GuardianStateJson -State $result.State) | Should BeExactly $stateBefore
    }
    It 'the runner''s result with the mascot in the delivery is the engine''s own' {
        $config = New-PetConfig
        $facts = New-PetFacts -FreeGB 4
        $direct = Invoke-GuardianDecision -Now $script:T0 -State (New-GuardianState) -Emergency (ConvertTo-GuardianEmergencySignals -Facts $facts -Config $config) -Config $config
        $r = Invoke-PetTick -Now $script:T0 -Facts $facts -Path (Join-Path $TestDrive 'same.json') -Config $config
        (ConvertTo-GuardianStateJson -State $r.Tick.State) | Should BeExactly (ConvertTo-GuardianStateJson -State $direct.State)
    }
    It 'the tray''s delivery shows the mascot after the toasts, and a mascot that fails never stops the tray' {
        $code = (Get-Command Start-GuardianTray).Definition
        $code | Should Match 'Send-GuardianNotifications[\s\S]*Update-GuardianTray[\s\S]*try \{ \[void\]\(Invoke-GuardianPetDelivery'
        (Get-Command Stop-GuardianTray).Definition | Should Match 'Close-GuardianPet'
    }
}

Describe 'Guardian mascot: where, and light' {
    It 'across: the right of the work area, the margin from it (unchanged)' {
        $area = [Windows.Rect]::new(0, 0, 1920, 1040)
        (Get-GuardianPetPosition -WorkArea $area -Width 170 -Height 300 -Margin 12).Left | Should Be 1738
        $right = Get-GuardianPetPosition -WorkArea ([Windows.Rect]::new(1920, 0, 1280, 984)) -Width 228 -Height 300 -Margin 12
        $right.Left | Should Be 2960          # a screen at x = 1920: its own right edge
    }
    It 'down: on the TOP EDGE of the taskbar - the bottom of the window is the bottom of the work area (no gap, the clock not covered)' {
        $area = [Windows.Rect]::new(0, 0, 1920, 1040)          # the taskbar: 1040 - 1080 under the work area
        $place = Get-GuardianPetPosition -WorkArea $area -Width 84 -Height 110 -Margin 12
        $place.Top + 110 | Should Be 1040                       # on its top edge: not 1080 (over the clock), not 1040 - 12 (a gap)
    }
    It 'bottomOffsetPx: + higher, - lower, by exactly that much' {
        $area = [Windows.Rect]::new(0, 0, 1920, 1040)
        foreach ($offset in 0, 6, 40, -4) {
            $place = Get-GuardianPetPosition -WorkArea $area -Width 84 -Height 110 -BottomOffset $offset
            $place.Top + 110 | Should Be (1040 - $offset)
        }
    }
    It 'the transparent rows under the feet are taken off: the FEET are on the edge, not the empty rows' {
        $place = Get-GuardianPetPosition -WorkArea ([Windows.Rect]::new(0, 0, 1920, 1040)) -Width 84 -Height 110 -FootPadding 2.75 -BottomOffset 0
        ($place.Top + 110 - 2.75) | Should Be 1040              # the feet line on the taskbar's top edge
        $place.Top + 110 | Should Be 1042.75                    # the window goes those empty rows below
    }
    It 'the transparent rows are counted from the pixels; the fewest of a set (the standing foot)' {
        # 3 x 4 BGRA: a drawn pixel in row 1, rows 2 and 3 empty
        $pixels = New-Object byte[] (3 * 4 * 4)
        $pixels[(1 * 12) + 4 + 3] = 255
        Get-TransparentBottomRows -Pixels $pixels -Width 3 -Height 4 -Stride 12 | Should Be 2
        Get-TransparentBottomRows -Pixels (New-Object byte[] 48) -Width 3 -Height 4 -Stride 12 | Should Be 4
        $faint = New-Object byte[] 48; $faint[(3 * 12) + 3] = 10           # almost transparent: not drawn
        Get-TransparentBottomRows -Pixels $faint -Width 3 -Height 4 -Stride 12 | Should Be 4
    }
    It 'the real frames: 5 empty rows under the feet in each set (the fewest), taken off at the size shown' {
        $saved = $script:GuardianPet
        try {
            $script:GuardianPet = @{ Frames = @{} }
            foreach ($folder in 'green_march', 'yellow_wary', 'red_alarm') { Get-GuardianPetFootRows -Bitmaps (Get-GuardianPetBitmaps -Folder $folder) | Should Be 5 }
        }
        finally { $script:GuardianPet = $saved }
    }
    It 'the window uses the main screen''s work area (its bottom = the taskbar''s top edge), the feet rows and bottomOffsetPx (the preview too: the same function)' {
        $code = (Get-Command Show-GuardianPetFolder).Definition
        $code | Should Match '\$area = \[Windows\.SystemParameters\]::WorkArea'
        $code | Should Match 'Get-GuardianPetPosition -WorkArea \$area '
        $code | Should Not Match 'PrimaryScreenHeight'
        $code | Should Match '-FootPadding \(\$pet\.FootRows\[\$Folder\] \* \$size\.Height / \$pet\.Current\[0\]\.PixelHeight\)'
        $code | Should Match '-BottomOffset \$config\.bottomOffsetPx'
        if (Test-DevFile 'tools\Preview-Pet.ps1') { (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Preview-Pet.ps1') -Raw) | Should Match 'Show-GuardianPetFolder' }
    }
    It 'bottomOffsetPx: 0 by default, and it may be below zero (other numbers may not)' {
        (Get-GuardianConfig).pet.bottomOffsetPx | Should Be 0
        Test-GuardianConfigValue -Name 'bottomOffsetPx' -Default 0 -Value -5 | Should Be -5
        Test-GuardianConfigValue -Name 'heightPx' -Default 110 -Value -5 | Should Be $null
    }
    It 'steps only while it moves: walking in / out the frames turn, standing it holds ONE frame (idleFrameIndex)' {
        Get-GuardianPetFrameIndex -Phase enter -Current 10 -Count 76 -IdleIndex 44 | Should Be 11
        Get-GuardianPetFrameIndex -Phase exit -Current 75 -Count 76 -IdleIndex 44 | Should Be 0
        foreach ($current in 0, 11, 44, 75) { Get-GuardianPetFrameIndex -Phase stay -Current $current -Count 76 -IdleIndex 44 | Should Be 44 }
        Get-GuardianPetFrameIndex -Phase stay -Current 3 -Count 76 -IdleIndex 200 | Should Be 75       # out of range: the last frame, never an error
        Get-GuardianPetFrameIndex -Phase stay -Current 3 -Count 0 -IdleIndex 44 | Should Be 0
    }
    It 'a whole visit: steps while walking in, one still frame in the corner, steps again after the turn (mirrored)' {
        $index = 0
        $seen = @{ enter = New-Object Collections.ArrayList; stay = New-Object Collections.ArrayList; exit = New-Object Collections.ArrayList }
        foreach ($ms in 0..200 | ForEach-Object { $_ * 1000 / 15 }) {          # 15 ticks a second, past the whole 11 s visit
            $motion = Get-GuardianPetMotion -ElapsedMs $ms -EnterMs 2500 -StayMs 6000 -ExitMs 2500 -Distance 120
            if (-not $motion.Visible) { break }
            $index = Get-GuardianPetFrameIndex -Phase $motion.Phase -Current $index -Count 76 -IdleIndex 64
            [void]$seen[$motion.Phase].Add($index)
        }
        @($seen.enter | Select-Object -Unique).Count | Should BeGreaterThan 30           # the march while walking in
        (@($seen.stay | Select-Object -Unique) -join ',') | Should Be '64'               # standing: the one calm frame only
        @($seen.exit | Select-Object -Unique).Count | Should BeGreaterThan 30            # the march again while walking out
        (Get-GuardianPetMotion -ElapsedMs 9000 -EnterMs 2500 -StayMs 6000 -ExitMs 2500 -Distance 120).Mirrored | Should Be $true
    }
    It 'the calm frame per colour comes from guardian.pet.idleFrameIndex (green 44, yellow 34, red 64), and the window uses it' {
        $idle = (Get-GuardianConfig).pet.idleFrameIndex
        $idle.green | Should Be 44
        $idle.yellow | Should Be 34
        $idle.red | Should Be 64
        (Get-Command Show-GuardianPetFolder).Definition | Should Match 'IdleIndex = \[int\]\$config\.idleFrameIndex\[\$Color\]'
        (Get-Command Step-GuardianPet).Definition | Should Match 'Get-GuardianPetFrameIndex -Phase \$motion\.Phase .* -IdleIndex \$walk\.IdleIndex'
    }
    It 'idleFrameIndex in the config: one whole number 0 or more per colour - else the default' {
        $default = $script:GuardianDefaults.pet.idleFrameIndex
        $ok = Test-GuardianConfigValue -Name 'idleFrameIndex' -Default $default -Value ([pscustomobject]@{ green = 1; yellow = 2; red = 3 })
        ($ok.Keys | ForEach-Object { "$_=$($ok[$_])" }) -join ',' | Should Be 'green=1,yellow=2,red=3'
        Test-GuardianConfigValue -Name 'idleFrameIndex' -Default $default -Value ([pscustomobject]@{ green = 1; yellow = -2; red = 3 }) | Should Be $null
        Test-GuardianConfigValue -Name 'idleFrameIndex' -Default $default -Value ([pscustomobject]@{ green = 1; red = 3 }) | Should Be $null
        Test-GuardianConfigValue -Name 'idleFrameIndex' -Default $default -Value 5 | Should Be $null
    }
    It 'the frames are read once per colour into memory, and the timer only switches them (no disk per frame)' {
        $bitmaps = (Get-Command Get-GuardianPetBitmaps).Definition
        $bitmaps | Should Match 'Frames\.ContainsKey'
        $bitmaps | Should Match 'BitmapCacheOption\]::OnLoad'
        (Get-Command Initialize-GuardianPet).Definition | Should Match 'framesPerSecond'
        $tick = [regex]::Match((Get-Command Initialize-GuardianPet).Definition, '\$animator\.add_Tick\(\{[\s\S]*?\}\)').Value
        $tick | Should Not Match 'Get-ChildItem|BitmapImage|ReadAll|Get-Content'
    }
    It 'nothing in the mascot changes the PC, and the scan never starts it' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot 'src\guardian\Guardian.Pet.ps1'), [ref]$null, [ref]$null)
        $calls = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } |
                Where-Object { $_ -match '^(Set|Remove|Restart|Clear|Enable|Disable|Install|Uninstall|Stop)-' })
        ($calls -join ',') | Should Be ''
        (Get-Command Start-Scan).Definition | Should Not Match 'Guardian'
    }
}

Describe 'Guardian mascot: the developer preview (tools\Preview-Pet.ps1)' {
    $preview = Join-Path $script:RepoRoot 'tools\Preview-Pet.ps1'
    if (-not (Test-Path -LiteralPath $preview)) {
        It 'tools\ is not in this edition' { Set-TestInconclusive -Message 'no tools\ in this edition' }
        return
    }
    $ast = [Management.Automation.Language.Parser]::ParseFile($preview, [ref]$null, [ref]$null)
    $calls = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ })
    It 'plays the module''s own window and code - nothing of its own (Initialize-GuardianPet, Show-GuardianPetFolder, the colour -> frames map)' {
        foreach ($name in 'Initialize-GuardianPet', 'Show-GuardianPetFolder', 'Get-GuardianPetFolder', 'Close-GuardianPet') { $calls -contains $name | Should Be $true }
        @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)).Count | Should Be 0
        (Get-Content -LiteralPath $preview -Raw) | Should Not Match 'BitmapImage|XamlReader|f_\d{3}\.png'
    }
    It 'is not the guardian: no reading, no engine, no state, no verdict, no notification' {
        $engine = @($calls | Where-Object { $_ -match 'Guardian(Decision|Plan|Tick|EmergencyFacts|DailyFacts|State|Mute|Reassurance|Notifications|Toast)|ConvertTo-Guardian|Invoke-GuardianPetDelivery|Get-GuardianPetDecision|Start-GuardianTray' })
        ($engine -join ',') | Should Be ''
        @($calls | Where-Object { $_ -match '^(Set|Remove|Restart|Clear|Enable|Disable|Install|Uninstall|Stop|New-Item|Out-File|Add-Content)' }).Count | Should Be 0
    }
    It 'the normal show and the preview play a folder with the same function' {
        (Get-Command Show-GuardianPet).Definition | Should Match 'Show-GuardianPetFolder -Folder \$Decision\.Folder -Seconds \$Decision\.Seconds -Color \$Decision\.Color'
        Show-GuardianPetFolder -Folder 'green_march' | Should Be $false           # no window made: nothing is shown
    }
    It 'never in a release (tools\ is not exported)' {
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Export-Public.ps1') -Raw) | Should Match "'tools', 'dist'"
    }
}

Describe 'Guardian mascot: size, walk and click (pure)' {
    It 'the size comes from guardian.pet.heightPx; the width keeps each frame''s proportions' {
        # the file's value, and the built-in default the same (a missing file changes nothing)
        (Get-GuardianConfig).pet.heightPx | Should Be 110
        $script:GuardianDefaults.pet.heightPx | Should Be 110
        $size = Get-GuardianPetSize -PixelWidth 113 -PixelHeight 200 -HeightPx 150
        $size.Height | Should Be 150
        $size.Width | Should Be 84.8
        (Get-GuardianPetSize -PixelWidth 152 -PixelHeight 200 -HeightPx 300).Width | Should Be 228
        (Get-GuardianPetSize -PixelWidth 152 -PixelHeight 0 -HeightPx 150).Width | Should Be 0
    }
    It 'the window takes its size from that (not from the frame files)' {
        $code = (Get-Command Show-GuardianPetFolder).Definition
        $code | Should Match 'Get-GuardianPetSize -PixelWidth .* -HeightPx \$config\.heightPx'
        $code | Should Match '\$pet\.Image\.Height = \$size\.Height'
    }
    It 'walks in from the right edge (not mirrored), marches in the corner, turns round (mirrored) and walks out, then hides' {
        $m = { param($ms) Get-GuardianPetMotion -ElapsedMs $ms -EnterMs 2000 -StayMs 6000 -ExitMs 2000 -Distance 100 }
        $start = & $m 0
        $start.Phase | Should Be 'enter'; $start.Offset | Should Be 100; $start.Mirrored | Should Be $false; $start.Visible | Should Be $true
        (& $m 1000).Offset | Should Be 50
        $stay = & $m 5000
        $stay.Phase | Should Be 'stay'; $stay.Offset | Should Be 0; $stay.Mirrored | Should Be $false
        $out = & $m 9000
        $out.Phase | Should Be 'exit'; $out.Offset | Should Be 50; $out.Mirrored | Should Be $true
        $gone = & $m 10000
        $gone.Phase | Should Be 'done'; $gone.Visible | Should Be $false
    }
    It 'sent off early (a click on red, red gone): turns round where it is and walks out from there' {
        $early = Get-GuardianPetMotion -ElapsedMs 1500 -EnterMs 2000 -StayMs 6000 -ExitMs 2000 -Distance 100 -LeaveAtMs 1000
        $early.Phase | Should Be 'exit'
        $early.Mirrored | Should Be $true
        $early.Offset | Should Be 62.5                # from 50 (where it was) towards 100
        (Get-GuardianPetMotion -ElapsedMs 3001 -EnterMs 2000 -StayMs 6000 -ExitMs 2000 -Distance 100 -LeaveAtMs 1000).Visible | Should Be $false
    }
    It 'red stays longer than green / yellow' {
        $config = Get-GuardianConfig
        $config.pet.alarmSeconds | Should BeGreaterThan $config.pet.showSeconds
    }
    It 'click: green / yellow hide it at once; red opens PC Scanner itself (as the desktop shortcut), then it walks away' {
        Get-GuardianPetClickAction -Color green | Should Be 'hide'
        Get-GuardianPetClickAction -Color yellow | Should Be 'hide'
        Get-GuardianPetClickAction -Color red | Should Be 'openScanner'
        $global:PetDone = New-Object Collections.ArrayList
        $sinks = @{ Launch = { param($Target) [void]$global:PetDone.Add("launch:$Target") }; Hide = { [void]$global:PetDone.Add('hide') }; Leave = { [void]$global:PetDone.Add('leave') } }
        try {
            Invoke-GuardianPetClick -Color yellow @sinks | Should Be 'hide'
            ($global:PetDone -join ',') | Should Be 'hide'
            $global:PetDone.Clear()
            Mock Get-GuardianScannerTarget { 'C:\PCS\PC Scanner.exe' }
            Invoke-GuardianPetClick -Color red @sinks | Should Be 'openScanner'
            ($global:PetDone -join ',') | Should Be 'launch:C:\PCS\PC Scanner.exe,leave'
        }
        finally { Remove-Variable -Name PetDone -Scope Global -ErrorAction SilentlyContinue }
    }
    It 'red: a click never just waves it away (no hide), and opening PC Scanner is only the app, not a scan' {
        $code = (Get-Command Invoke-GuardianPetClick).Definition
        $code | Should Not Match 'Start-Scan|Invoke-Fix|-Scan'
        $global:PetHidden = $false
        Mock Get-GuardianScannerTarget { $null }
        Mock Write-Log { }
        [void](Invoke-GuardianPetClick -Color red -Launch { } -Hide { $global:PetHidden = $true } -Leave { })
        $global:PetHidden | Should Be $false
        Remove-Variable -Name PetHidden -Scope Global -ErrorAction SilentlyContinue
    }
}

# a Describe of its own: the tests above mock Get-GuardianScannerTarget, and a Pester 3 mock stays for the whole Describe
Describe 'Guardian mascot: what a red click opens' {
    It 'PC Scanner is started as the desktop shortcut starts it: "PC Scanner.exe", else Start.bat' {
        $root = Join-Path $TestDrive 'app'
        [void](New-Item -ItemType Directory -Path $root -Force)
        Get-GuardianScannerTarget -Root $root | Should Be $null
        Set-Content -LiteralPath (Join-Path $root 'Start.bat') -Value '@echo off'
        Get-GuardianScannerTarget -Root $root | Should Be (Join-Path $root 'Start.bat')
        Set-Content -LiteralPath (Join-Path $root 'PC Scanner.exe') -Value 'x'
        Get-GuardianScannerTarget -Root $root | Should Be (Join-Path $root 'PC Scanner.exe')
    }
    It 'it follows the tray: a red mascot walks away only when the tray is no longer red (mute, problem gone)' {
        $code = (Get-Command Update-GuardianPetForState).Definition
        $code | Should Match "Walk\.Color -eq 'red' -and \`$TrayColor -ne 'red'"
        (Get-Command Update-GuardianTray).Definition | Should Match 'Update-GuardianPetForState -TrayColor \$status\.Color'
        Update-GuardianPetForState -TrayColor green          # no mascot: nothing happens
    }
    It 'one timer moves it and switches the frames; nothing read from the disk per frame' {
        $step = (Get-Command Step-GuardianPet).Definition
        $step | Should Match 'Get-GuardianPetMotion'
        $step | Should Not Match 'Get-ChildItem|BitmapImage|ReadAll|Get-Content'
    }
}