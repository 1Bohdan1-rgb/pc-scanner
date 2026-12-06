<#
    THE GUARDIAN, stage 2b: the mascot (desktop pet). It decides nothing and invents nothing: it only SHOWS, as the tray
    does, what the engine returned - and only when the engine returned something to tell.

      when      a tick delivered notifications (the engine's own: an alarm, a daily finding, the weekly summary, "all good"
                or the honest "not everything was checked"). No notification = no mascot. So mute and inform-once are the
                engine's: a muted or already told finding brings no notification, and no mascot; "all good" comes only
                as often as the engine says it (reassurance.hours) and only when it was really checked and clean. A red
                finding that gets WORSE is told again by the engine - and the mascot comes back with it.
      colour    the tray's colour (Get-GuardianTrayStatus, the same state): green -> green_march, yellow -> yellow_wary,
                red -> red_alarm (assets\guardian\<folder>\f_000.png ... : transparent PNG, 15 frames per second)
      size      guardian.pet.heightPx high on the screen; the width follows each frame's own proportions
      standing  its feet on the top edge of the taskbar (the bottom of the main screen's work area): no gap to the desktop,
                the clock and the tray not covered; the transparent rows under the feet in the frames taken off;
                guardian.pet.bottomOffsetPx moves it up (+) or down (-)
      steps     only while it moves (walking in, walking out): the frames turn. Standing in the corner it holds ONE calm
                frame, guardian.pet.idleFrameIndex of its colour (green: feet together; yellow: the worried look and the
                drop; red: the "!")
      movement  it walks in from the right edge of the work area to the bottom right corner (pet.enterSeconds), stands
                there (pet.showSeconds; red: pet.alarmSeconds - longer), turns round (the frames mirrored) and walks back
                out (pet.exitSeconds), then hides. One timer: every tick the next frame and the next position.
      click     green / yellow: hides it at once. Red: opens PC Scanner itself (as the desktop shortcut does - the app, not
                a scan), then it walks away; a click does not just wave red away - besides that, only the tray (mute /
                the state turning from red) sends it off.
    guardian.enabled = false or guardian.pet.enabled = false: no window is ever made. Nothing here changes the PC.
#>

$script:GuardianPetFolders = @{ green = 'green_march'; yellow = 'yellow_wary'; red = 'red_alarm' }
$script:GuardianPet = $null      # the window, its image, its timer, the frames already loaded (per colour), the walk

# ============================================================================
#  Decisions (pure)
# ============================================================================
function Get-GuardianPetFolder {
    param([Parameter(Mandatory)][string]$Color)
    if (-not $script:GuardianPetFolders.ContainsKey($Color)) { throw "No mascot for the colour '$Color'." }
    $script:GuardianPetFolders[$Color]
}

<#
    Show the mascot now? Only for notifications the engine returned in this tick ("skip" is the engine saying nothing),
    only when the guardian and the mascot are on. The colour is the tray's, from the same state - never its own verdict.
    Seconds = how long it marches in the corner (red: longer).
#>
function Get-GuardianPetDecision {
    param([object[]]$Notifications, [Parameter(Mandatory)]$State, [Parameter(Mandatory)][datetime]$Now, $Config = (Get-GuardianConfig))
    $none = [pscustomobject]@{ Show = $false; Color = $null; Folder = $null; Seconds = 0 }
    if (-not $Config.enabled -or -not $Config.pet.enabled) { return $none }
    $told = @($Notifications | Where-Object { $_ -and $_.Kind -ne 'skip' })
    if (-not $told.Count) { return $none }
    $color = (Get-GuardianTrayStatus -State $State -Now $Now -Config $Config).Color
    [pscustomobject]@{
        Show    = $true
        Color   = $color
        Folder  = Get-GuardianPetFolder -Color $color
        Seconds = [double]$(if ($color -eq 'red') { $Config.pet.alarmSeconds } else { $Config.pet.showSeconds })
    }
}

<#
    Where it stops. Pure.
      across  the right of the work area of the main screen, -Margin from it (as before)
      down    its FEET on the top edge of the taskbar = the bottom of the main screen's work area (no gap to the desktop,
              and the clock / tray are not covered): the window's bottom = WorkArea.Bottom + -FootPadding (the
              transparent rows under the feet in the frames, at the size shown) - -BottomOffset
              (guardian.pet.bottomOffsetPx: + higher, - lower)
#>
function Get-GuardianPetPosition {
    param([Parameter(Mandatory)]$WorkArea, [double]$Width, [double]$Height, [double]$Margin = 12, [double]$FootPadding = 0, [double]$BottomOffset = 0)
    [pscustomobject]@{ Left = [double]$WorkArea.Right - $Width - $Margin; Top = [double]$WorkArea.Bottom - $Height + $FootPadding - $BottomOffset }
}

<#
    The frame to show. Pure. Moving (walking in, walking out after the turn): the next frame - the march. Standing in the
    corner: ONE calm frame (-IdleIndex, guardian.pet.idleFrameIndex of its colour), no steps.
#>
function Get-GuardianPetFrameIndex {
    param([string]$Phase, [int]$Current, [int]$Count, [int]$IdleIndex = 0)
    if ($Count -le 0) { return 0 }
    if ($Phase -in 'enter', 'exit') { return ($Current + 1) % $Count }
    [math]::Min([math]::Max(0, $IdleIndex), $Count - 1)
}

<#
    Transparent rows under the feet of one frame: from the bottom, rows whose every pixel is (almost) transparent. Pure:
    -Pixels = BGRA bytes (-Stride per row). Alpha above -Threshold counts as drawn.
#>
function Get-TransparentBottomRows {
    param([byte[]]$Pixels, [int]$Width, [int]$Height, [int]$Stride, [int]$Threshold = 16)
    $rows = 0
    for ($y = $Height - 1; $y -ge 0; $y--) {
        $row = $y * $Stride
        for ($x = 0; $x -lt $Width; $x++) { if ($Pixels[$row + 4 * $x + 3] -gt $Threshold) { return $rows } }
        $rows++
    }
    $rows
}

# The transparent rows under the feet of a set of frames: the FEWEST of them (the standing foot touches the panel; a
# foot lifted in the march stays lifted). In the frames' own pixels.
function Get-GuardianPetFootRows {
    param([object[]]$Bitmaps)
    $fewest = $null
    foreach ($bitmap in @($Bitmaps | Where-Object { $_ })) {
        $bgra = New-Object Windows.Media.Imaging.FormatConvertedBitmap($bitmap, [Windows.Media.PixelFormats]::Bgra32, $null, 0)
        $stride = $bgra.PixelWidth * 4
        $pixels = New-Object byte[] ($stride * $bgra.PixelHeight)
        $bgra.CopyPixels($pixels, $stride, 0)
        $rows = Get-TransparentBottomRows -Pixels $pixels -Width $bgra.PixelWidth -Height $bgra.PixelHeight -Stride $stride
        if ($null -eq $fewest -or $rows -lt $fewest) { $fewest = $rows }
    }
    if ($null -eq $fewest) { 0 } else { $fewest }
}

# The size on the screen: -HeightPx high, the width in the frame's own proportions.
function Get-GuardianPetSize {
    param([double]$PixelWidth, [double]$PixelHeight, [double]$HeightPx = 150)
    if ($PixelHeight -le 0 -or $HeightPx -le 0) { return [pscustomobject]@{ Width = 0.0; Height = 0.0 } }
    [pscustomobject]@{ Width = [math]::Round($PixelWidth * $HeightPx / $PixelHeight, 1); Height = [double]$HeightPx }
}

<#
    Where the mascot is after -ElapsedMs, as an offset to the right of its corner (0 = in the corner, -Distance = just
    out of the work area). Pure.
      enter   walking in from the edge (not mirrored), the offset going from Distance to 0
      stay    marching in the corner
      exit    turned round (mirrored), walking back out; it starts at -LeaveAtMs when given (a click), from where it is
      done    out: hidden
#>
function Get-GuardianPetMotion {
    param([double]$ElapsedMs, [double]$EnterMs, [double]$StayMs, [double]$ExitMs, [double]$Distance, $LeaveAtMs = $null)
    $enterOffset = { param($t) if ($EnterMs -le 0 -or $t -ge $EnterMs) { 0.0 } else { $Distance * (1 - $t / $EnterMs) } }
    $leave = if ($null -ne $LeaveAtMs) { [math]::Max(0, [double]$LeaveAtMs) } else { $EnterMs + $StayMs }
    if ($ElapsedMs -lt $leave) {
        $phase = if ($ElapsedMs -lt $EnterMs) { 'enter' } else { 'stay' }
        return [pscustomobject]@{ Phase = $phase; Offset = [math]::Round((& $enterOffset $ElapsedMs), 2); Mirrored = $false; Visible = $true }
    }
    $from = & $enterOffset $leave
    $t = $ElapsedMs - $leave
    if ($ExitMs -le 0 -or $t -ge $ExitMs) { return [pscustomobject]@{ Phase = 'done'; Offset = $Distance; Mirrored = $true; Visible = $false } }
    [pscustomobject]@{ Phase = 'exit'; Offset = [math]::Round($from + ($Distance - $from) * $t / $ExitMs, 2); Mirrored = $true; Visible = $true }
}

# What a click does: green / yellow = hide it; red = open PC Scanner (then it walks away). Pure.
function Get-GuardianPetClickAction {
    param([string]$Color)
    if ($Color -eq 'red') { 'openScanner' } else { 'hide' }
}

# PC Scanner as the desktop shortcut starts it: "PC Scanner.exe" next to the app; Start.bat where there is none (a copy
# of the repository). $null = neither is there.
function Get-GuardianScannerTarget {
    param([string]$Root = $script:AppRoot)
    $launcher = Get-AppLauncherPath -Root $Root
    if ($launcher) { return $launcher }
    $bat = Join-Path $Root 'Start.bat'
    if (Test-Path -LiteralPath $bat -PathType Leaf) { return $bat }
    $null
}

# A click, carried out. -Launch / -Hide / -Leave stand in for the window (tests). Returns what was done.
function Invoke-GuardianPetClick {
    param([string]$Color, [scriptblock]$Launch = { param($Target) Start-Process -FilePath $Target -WorkingDirectory (Split-Path -Parent $Target) },
        [scriptblock]$Hide = { Hide-GuardianPet }, [scriptblock]$Leave = { Start-GuardianPetExit })
    $action = Get-GuardianPetClickAction -Color $Color
    if ($action -eq 'hide') { & $Hide; return $action }
    $target = Get-GuardianScannerTarget
    if ($target) { & $Launch $target } else { Write-Log -Level WARN -Message 'Guardian: PC Scanner itself was not found to open.' }
    & $Leave
    $action
}

# The frames of one folder, in their order (f_000.png, f_001.png, ...). None = no mascot for it.
function Get-GuardianPetFrames {
    param([Parameter(Mandatory)][string]$Folder, [string]$Root = (Join-Path $script:AppRoot 'assets\guardian'))
    $path = Join-Path $Root $Folder
    if (-not (Test-Path -LiteralPath $path -PathType Container)) { return @() }
    @(Get-ChildItem -LiteralPath $path -Filter 'f_*.png' -File | Sort-Object Name | ForEach-Object FullName)
}

# ============================================================================
#  The window (WPF): transparent, always on top, not in the taskbar
# ============================================================================
$script:GuardianPetXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" Topmost="True" ShowInTaskbar="False"
        ResizeMode="NoResize" SizeToContent="WidthAndHeight" ShowActivated="False" Focusable="False" Cursor="Hand">
    <Image Name="Frame" Stretch="Uniform" SnapsToDevicePixels="True" RenderTransformOrigin="0.5,0.5">
        <Image.RenderTransform>
            <ScaleTransform x:Name="Turn" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" ScaleX="1" ScaleY="1"/>
        </Image.RenderTransform>
    </Image>
</Window>
'@

# The frames of one colour, read ONCE into memory (frozen, no file kept open): the timer never reads the disk.
function Get-GuardianPetBitmaps {
    param([Parameter(Mandatory)][string]$Folder)
    $pet = $script:GuardianPet
    if ($pet.Frames.ContainsKey($Folder)) { return , $pet.Frames[$Folder] }
    $bitmaps = New-Object Collections.Generic.List[object]
    foreach ($file in @(Get-GuardianPetFrames -Folder $Folder)) {
        $bitmap = New-Object Windows.Media.Imaging.BitmapImage
        $bitmap.BeginInit()
        $bitmap.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bitmap.UriSource = New-Object Uri $file
        $bitmap.EndInit()
        $bitmap.Freeze()
        $bitmaps.Add($bitmap)
    }
    $pet.Frames[$Folder] = $bitmaps.ToArray()
    , $pet.Frames[$Folder]
}

function Initialize-GuardianPet {
    param($Config = (Get-GuardianConfig))
    if ($script:GuardianPet) { return $true }
    if (-not $Config.enabled -or -not $Config.pet.enabled) { return $false }
    $window = [Windows.Markup.XamlReader]::Parse($script:GuardianPetXaml)
    $image = $window.FindName('Frame')
    $pet = @{ Window = $window; Image = $image; Turn = $image.RenderTransform; Frames = @{}; FootRows = @{}; Current = @(); Index = 0; Animator = $null; Walk = $null; Config = $Config }
    # ONE timer: the next frame and the next position, every 1 / framesPerSecond s
    $animator = New-Object Windows.Threading.DispatcherTimer
    $animator.Interval = [TimeSpan]::FromMilliseconds(1000.0 / [math]::Max(1, $Config.pet.framesPerSecond))
    $animator.add_Tick({ Step-GuardianPet })
    $window.add_MouseLeftButtonUp({ $p = $script:GuardianPet; if ($p -and $p.Walk) { [void](Invoke-GuardianPetClick -Color $p.Walk.Color) } })
    $pet.Animator = $animator
    $script:GuardianPet = $pet
    $true
}

function Step-GuardianPet {
    $pet = $script:GuardianPet
    if (-not $pet -or -not $pet.Walk -or -not $pet.Current.Count) { return }
    $walk = $pet.Walk
    $motion = Get-GuardianPetMotion -ElapsedMs $walk.Clock.Elapsed.TotalMilliseconds -EnterMs $walk.EnterMs -StayMs $walk.StayMs -ExitMs $walk.ExitMs -Distance $walk.Distance -LeaveAtMs $walk.LeaveAtMs
    if (-not $motion.Visible) { Hide-GuardianPet; return }
    # walking = the frames turn; standing = one calm frame (the window still moves smoothly with the same timer)
    $pet.Index = Get-GuardianPetFrameIndex -Phase $motion.Phase -Current $pet.Index -Count $pet.Current.Count -IdleIndex $walk.IdleIndex
    $pet.Image.Source = $pet.Current[$pet.Index]
    $pet.Turn.ScaleX = if ($motion.Mirrored) { -1 } else { 1 }
    $pet.Window.Left = $walk.RestLeft + $motion.Offset
}

function Show-GuardianPet {
    param([Parameter(Mandatory)]$Decision)
    if (-not $Decision.Show -or -not (Initialize-GuardianPet)) { return $false }
    Show-GuardianPetFolder -Folder $Decision.Folder -Seconds $Decision.Seconds -Color $Decision.Color
}

<#
    Inside the module: walks ONE frame folder in, marches -Seconds, turns and walks out - in the window made by
    Initialize-GuardianPet. It decides nothing: Show-GuardianPet calls it for the engine's decision, tools\Preview-Pet.ps1
    (a visual check of the frames, for the developer) for each folder in turn. -Color is the tray's colour (the click).
#>
function Show-GuardianPetFolder {
    param([Parameter(Mandatory)][string]$Folder, [double]$Seconds = 6, [string]$Color = 'green')
    $pet = $script:GuardianPet
    if (-not $pet) { return $false }
    $frames = Get-GuardianPetBitmaps -Folder $Folder
    if (-not @($frames).Count) { Write-Log -Level WARN -Message "Guardian: no mascot frames in assets\guardian\$Folder - not shown."; return $false }
    $config = $pet.Config.pet
    $pet.Current = @($frames)
    $pet.Index = 0
    $pet.Image.Source = $pet.Current[0]
    $size = Get-GuardianPetSize -PixelWidth $pet.Current[0].PixelWidth -PixelHeight $pet.Current[0].PixelHeight -HeightPx $config.heightPx
    $pet.Image.Width = $size.Width
    $pet.Image.Height = $size.Height
    $pet.Turn.ScaleX = 1
    $area = [Windows.SystemParameters]::WorkArea                   # the main screen without the taskbar: its right edge, and its bottom = the taskbar's top edge
    if (-not $pet.FootRows.ContainsKey($Folder)) { $pet.FootRows[$Folder] = Get-GuardianPetFootRows -Bitmaps $pet.Current }      # once per colour
    $place = Get-GuardianPetPosition -WorkArea $area -Width $size.Width -Height $size.Height `
        -Margin $config.marginPx -FootPadding ($pet.FootRows[$Folder] * $size.Height / $pet.Current[0].PixelHeight) -BottomOffset $config.bottomOffsetPx
    $pet.Walk = @{
        Color = $Color; Clock = [Diagnostics.Stopwatch]::StartNew(); LeaveAtMs = $null; IdleIndex = [int]$config.idleFrameIndex[$Color]
        EnterMs = 1000.0 * $config.enterSeconds; StayMs = 1000.0 * [math]::Max(1, $Seconds); ExitMs = 1000.0 * $config.exitSeconds
        RestLeft = $place.Left; Distance = [double]$area.Right - $place.Left            # out to the edge of the work area
    }
    $pet.Window.Left = $place.Left + $pet.Walk.Distance
    $pet.Window.Top = $place.Top
    if (-not $pet.Window.IsVisible) { $pet.Window.Show() }
    $pet.Animator.Start()
    $true
}

# Turn round and walk out now (a red one after its click, or when the tray no longer shows red).
function Start-GuardianPetExit {
    $pet = $script:GuardianPet
    if (-not $pet -or -not $pet.Walk -or $null -ne $pet.Walk.LeaveAtMs) { return }
    $pet.Walk.LeaveAtMs = $pet.Walk.Clock.Elapsed.TotalMilliseconds
}

# The tray's state changed (a mute, a finding gone): a red mascot whose red is gone walks away. It follows the tray.
function Update-GuardianPetForState {
    param([Parameter(Mandatory)]$TrayColor)
    $pet = $script:GuardianPet
    if ($pet -and $pet.Walk -and $pet.Walk.Color -eq 'red' -and $TrayColor -ne 'red') { Start-GuardianPetExit }
}

function Hide-GuardianPet {
    $pet = $script:GuardianPet
    if (-not $pet) { return }
    $pet.Animator.Stop()
    $pet.Walk = $null
    if ($pet.Window.IsVisible) { $pet.Window.Hide() }
}

function Close-GuardianPet {
    $pet = $script:GuardianPet
    if (-not $pet) { return }
    Hide-GuardianPet
    $pet.Window.Close()
    $script:GuardianPet = $null
}

# After a tick's delivery: the mascot for the engine's notifications, or nothing. Changes neither them nor the state.
function Invoke-GuardianPetDelivery {
    param([object[]]$Notifications, $State, [datetime]$Now = (Get-Date), $Config = (Get-GuardianConfig), [scriptblock]$Show = { param($Decision) Show-GuardianPet -Decision $Decision })
    $current = if ($State) { $State } else { Read-GuardianState }
    $decision = Get-GuardianPetDecision -Notifications $Notifications -State $current -Now $Now -Config $Config
    if ($decision.Show) { [void](& $Show $decision) }
    $decision
}
