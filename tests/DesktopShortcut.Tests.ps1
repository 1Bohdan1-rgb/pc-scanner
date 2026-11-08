. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The app's icon file, and the "PC Scanner" shortcut on the desktop at the first start (src\setup\DesktopShortcut.ps1).
# The desktop here is a test folder: nothing is put on this PC's desktop.

Describe 'The icon file' {
    It 'assets\pcscanner.ico is there, and is an icon with the sizes Windows asks for' {
        $path = Join-Path $script:RepoRoot 'assets\pcscanner.ico'
        Test-Path -LiteralPath $path -PathType Leaf | Should Be $true
        $script:Paths.AppIcon | Should Be $path
        $decoder = New-Object Windows.Media.Imaging.IconBitmapDecoder ([Uri]$path), 'None', 'OnLoad'
        $sizes = @($decoder.Frames | ForEach-Object PixelWidth)
        foreach ($size in 16, 32, 48, 256) { $sizes -contains $size | Should Be $true }
    }
    It 'its corners are see-through, so it sits well on a dark taskbar' {
        $decoder = New-Object Windows.Media.Imaging.IconBitmapDecoder ([Uri](Join-Path $script:RepoRoot 'assets\pcscanner.ico')), 'None', 'OnLoad'
        $frame = New-Object Windows.Media.Imaging.FormatConvertedBitmap (@($decoder.Frames | Where-Object PixelWidth -eq 256)[0]), ([Windows.Media.PixelFormats]::Bgra32), $null, 0
        $pixels = New-Object byte[] (256 * 256 * 4)
        $frame.CopyPixels($pixels, 256 * 4, 0)
        $alpha = { param($x, $y) $pixels[($y * 256 + $x) * 4 + 3] }
        (& $alpha 0 0) | Should Be 0
        (& $alpha 255 255) | Should Be 0
        (& $alpha 128 128) | Should Be 255      # the middle of the logo is solid
    }
}

Describe 'Desktop shortcut: when it is made' {
    $base = @{ Done = ''; Demo = $false; ViewOnly = $false; DriveType = 'Fixed'; SameUser = $true; Desktop = 'C:\Users\x\Desktop'; Launcher = 'C:\PC Scanner\Запустити PC Scanner.bat'; Icon = 'C:\PC Scanner\assets\pcscanner.ico'; Exists = $false }
    foreach ($case in @(
            @{ Name = 'the first start, from this PC''s own disk'; Change = @{}; Create = $true; Record = 'created' }
            @{ Name = 'once made (or deleted since)'; Change = @{ Done = 'created' }; Create = $false; Record = $null }
            @{ Name = 'one is there already'; Change = @{ Exists = $true }; Create = $false; Record = 'found' }
            @{ Name = 'from a USB stick'; Change = @{ DriveType = 'Removable' }; Create = $false; Record = $null }
            @{ Name = 'from a network drive'; Change = @{ DriveType = 'Network' }; Create = $false; Record = $null }
            @{ Name = 'view-only mode'; Change = @{ ViewOnly = $true }; Create = $false; Record = $null }
            @{ Name = 'demo mode'; Change = @{ Demo = $true }; Create = $false; Record = $null }
            @{ Name = 'rights from another account'; Change = @{ SameUser = $false }; Create = $false; Record = $null }
            @{ Name = 'no launcher next to the app'; Change = @{ Launcher = '' }; Create = $false; Record = $null }
            @{ Name = 'no icon'; Change = @{ Icon = '' }; Create = $false; Record = $null }
        )) {
        It "$($case.Name): make = $($case.Create)" {
            $facts = $base.Clone()
            foreach ($key in $case.Change.Keys) { $facts[$key] = $case.Change[$key] }
            $plan = Get-DesktopShortcutPlan @facts
            $plan.Create | Should Be $case.Create
            $plan.Record | Should Be $case.Record
            if (-not $plan.Create) { $plan.Why | Should Not BeNullOrEmpty }
        }
    }
    It 'a network path, and this PC''s own disk, are told apart' {
        Get-AppDriveType -Root '\\server\share\PC Scanner' | Should Be 'Network'
        Get-AppDriveType -Root $env:SystemRoot | Should Be 'Fixed'
    }
    It 'the launcher it opens is "Запустити PC Scanner.bat" next to the app, not Start.bat' {
        $launcher = Get-AppLauncherPath -Root $script:RepoRoot
        Split-Path -Leaf $launcher | Should Be 'Запустити PC Scanner.bat'
        (Get-Content -LiteralPath $launcher -Raw) | Should Match 'RunAs'      # the same UAC question, and view-only if declined
    }
}

Describe 'Desktop shortcut: at the first start' {
    $desktop = Join-Path $TestDrive 'Desktop'
    [void](New-Item -ItemType Directory -Path $desktop)
    Mock Get-DesktopFolder { $desktop }
    Mock Get-SignedInUser { [pscustomobject]@{ IsProcessUser = $true } }
    # Pester 3 keeps a Mock made inside an It for the Its after it: these are set once, and each test sets their values
    Mock Get-AppDriveType { $global:TestDriveType }
    Mock New-DesktopShortcut -ParameterFilter { $global:TestShortcutFails } { throw 'Access is denied' }
    Mock Save-Settings { }
    Mock Write-Log { }
    $saved = @{ Extra = $script:SettingsExtra; Demo = $script:DemoMode; View = $script:ViewOnlyMode }
    BeforeEach {
        $script:SettingsExtra = [ordered]@{}
        $script:DemoMode = $false
        $script:ViewOnlyMode = $false
        $global:TestDriveType = 'Fixed'
        $global:TestShortcutFails = $false
        Remove-Item -LiteralPath (Join-Path $desktop 'PC Scanner.lnk') -Force -ErrorAction SilentlyContinue
    }

    It 'makes it: "PC Scanner", opening the launcher, with the app''s icon and no console window in sight' {
        (Initialize-DesktopShortcut).Create | Should Be $true
        $path = Join-Path $desktop 'PC Scanner.lnk'
        Test-Path -LiteralPath $path | Should Be $true
        $shortcut = Read-DesktopShortcut -Path $path
        $shortcut.Target | Should Be (Get-AppLauncherPath)          # Cyrillic in its name, kept whole
        $shortcut.Target | Should Match 'Запустити PC Scanner\.bat$'
        $shortcut.Folder | Should Be $script:AppRoot
        $shortcut.Icon | Should Be $script:Paths.AppIcon
        $shortcut.IconIndex | Should Be 0
        $shortcut.Show | Should Be 7
    }
    It 'says so in settings.json, so it is made only once' {
        [void](Initialize-DesktopShortcut)
        $script:SettingsExtra['desktopShortcut'] | Should Be 'created'
        Assert-MockCalled Save-Settings -Times 1 -Exactly -Scope It
    }
    It 'deleted by the person, it is not made again' {
        [void](Initialize-DesktopShortcut)
        Remove-Item -LiteralPath (Join-Path $desktop 'PC Scanner.lnk')
        (Initialize-DesktopShortcut).Create | Should Be $false
        Test-Path -LiteralPath (Join-Path $desktop 'PC Scanner.lnk') | Should Be $false
    }
    It 'one that is there already is left as it is' {
        $mine = Join-Path $desktop 'PC Scanner.lnk'
        [IO.File]::WriteAllText($mine, 'the person''s own')
        (Initialize-DesktopShortcut).Record | Should Be 'found'
        Get-Content -LiteralPath $mine -Raw | Should Be 'the person''s own'
        $script:SettingsExtra['desktopShortcut'] | Should Be 'found'
    }
    It 'from a USB stick: nothing on the desktop, and nothing written, so a start from this PC''s disk later still makes it' {
        $global:TestDriveType = 'Removable'
        (Initialize-DesktopShortcut).Create | Should Be $false
        Test-Path -LiteralPath (Join-Path $desktop 'PC Scanner.lnk') | Should Be $false
        $script:SettingsExtra.Contains('desktopShortcut') | Should Be $false
        Assert-MockCalled Save-Settings -Times 0 -Exactly -Scope It
    }
    It 'in view-only mode, nothing' {
        $script:ViewOnlyMode = $true
        (Initialize-DesktopShortcut).Create | Should Be $false
        Test-Path -LiteralPath (Join-Path $desktop 'PC Scanner.lnk') | Should Be $false
    }
    It 'when it cannot be made, PC Scanner goes on, and tries again next time' {
        $global:TestShortcutFails = $true
        { Initialize-DesktopShortcut } | Should Not Throw
        $script:SettingsExtra.Contains('desktopShortcut') | Should Be $false
        Assert-MockCalled Write-Log -Scope It -ParameterFilter { $Level -eq 'WARN' -and $Message -like '*could not be made*' }
    }
    It 'the log never holds the desktop''s path, which names the user' {
        [void](Initialize-DesktopShortcut)
        Assert-MockCalled Write-Log -Times 0 -Scope It -ParameterFilter { $Message -like "*$desktop*" }
    }

    It 'Cyrillic anywhere in the paths is kept whole, whatever the system''s code page' {
        $folder = Join-Path $TestDrive 'Мої програми\PC Scanner'
        [void](New-Item -ItemType Directory -Path $folder)
        $target = Join-Path $folder 'Запустити PC Scanner.bat'; [IO.File]::WriteAllText($target, '@echo off')
        $icon = Join-Path $folder 'іконка.ico'; Copy-Item -LiteralPath $script:Paths.AppIcon -Destination $icon
        $link = Join-Path $desktop 'Ярлик.lnk'
        New-DesktopShortcut -Path $link -Target $target -Icon $icon
        $read = Read-DesktopShortcut -Path $link
        $read.Target | Should Be $target
        $read.Folder | Should Be $folder
        $read.Icon | Should Be $icon
    }

    $script:SettingsExtra = $saved.Extra; $script:DemoMode = $saved.Demo; $script:ViewOnlyMode = $saved.View
}
