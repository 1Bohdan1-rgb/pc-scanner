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
        foreach ($size in 16, 32, 48, 128, 256) { $sizes -contains $size | Should Be $true }
    }
    It 'its source is in the repository: Lucide "shield" + "activity" (ISC), and the notice goes with every copy' {
        $notice = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'assets\ICON-ATTRIBUTION.txt') -Raw
        $notice | Should Match ([regex]::Escape('Copyright (c) 2026 Lucide Icons and Contributors'))
        $notice | Should Match ([regex]::Escape('Permission to use, copy, modify, and/or distribute this software for any'))
        if (-not (Test-DevFile 'tools\Export-Public.ps1')) { return }          # the source .svg and tools\ are not in this edition
        $svg = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'assets\pcscanner.svg') -Raw
        $svg | Should Match ([regex]::Escape('M20 13c0 5-3.5 7.5-7.66 8.95'))          # Lucide "shield", as published
        $svg | Should Match ([regex]::Escape('M22 12h-2.48a2 2 0 0 0-1.93 1.46'))       # Lucide "activity", as published
        $svg | Should Match 'ISC'
        Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Export-Public.ps1') -Raw | Should Match ([regex]::Escape("'assets\ICON-ATTRIBUTION.txt'"))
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
    It 'it is green (v1.1), in every size: the logo''s background, not blue any more; the shield and the pulse stay white' {
        $decoder = New-Object Windows.Media.Imaging.IconBitmapDecoder ([Uri](Join-Path $script:RepoRoot 'assets\pcscanner.ico')), 'None', 'OnLoad'
        foreach ($source in $decoder.Frames) {
            $size = $source.PixelWidth
            $frame = New-Object Windows.Media.Imaging.FormatConvertedBitmap $source, ([Windows.Media.PixelFormats]::Bgra32), $null, 0
            $pixels = New-Object byte[] ($size * $size * 4)
            $frame.CopyPixels($pixels, $size * 4, 0)
            $green = 0; $blue = 0
            for ($i = 0; $i -lt $pixels.Length; $i += 4) {
                if ($pixels[$i + 3] -lt 200) { continue }
                $b, $g, $r = $pixels[$i], $pixels[$i + 1], $pixels[$i + 2]
                if ($g -gt $r + 40 -and $g -gt $b + 40) { $green++ }
                if ($b -gt $r + 40 -and $b -gt $g + 40) { $blue++ }
            }
            $green | Should BeGreaterThan ($size * $size / 3)
            $blue | Should Be 0
        }
        $frame = New-Object Windows.Media.Imaging.FormatConvertedBitmap (@($decoder.Frames | Where-Object PixelWidth -eq 256)[0]), ([Windows.Media.PixelFormats]::Bgra32), $null, 0
        $pixels = New-Object byte[] (256 * 256 * 4); $frame.CopyPixels($pixels, 256 * 4, 0)
        $white = 0
        for ($i = 0; $i -lt $pixels.Length; $i += 4) { if ($pixels[$i + 3] -gt 200 -and $pixels[$i] -gt 230 -and $pixels[$i + 1] -gt 230 -and $pixels[$i + 2] -gt 230) { $white++ } }
        $white | Should BeGreaterThan 3000      # the white shield outline and the pulse line
    }
}

Describe 'Desktop shortcut: when it is made' {
    $base = @{ Done = ''; Demo = $false; ViewOnly = $false; DriveType = 'Fixed'; SameUser = $true; Desktop = 'C:\Users\x\Desktop'; Launcher = 'C:\PC Scanner\PC Scanner.exe'; Icon = 'C:\PC Scanner\assets\pcscanner.ico'; Exists = $false }
    foreach ($case in @(
            @{ Name = 'the first start, from this PC''s own disk'; Change = @{}; Create = $true; Record = 'created' }
            @{ Name = 'once made (or deleted since)'; Change = @{ Done = 'created' }; Create = $false; Record = $null }
            @{ Name = 'one is there already, and right (this .exe, this icon)'; Change = @{ Exists = $true; Current = $true }; Create = $false; Record = 'found' }
            @{ Name = 'one is there already, of another copy or with the old icon: brought up to date, no second one'; Change = @{ Exists = $true }; Create = $true; Record = 'created'; Retarget = $true }
            @{ Name = 'one is there already, but from a USB stick: left alone'; Change = @{ Exists = $true; DriveType = 'Removable' }; Create = $false; Record = $null }
            @{ Name = 'one is there already, but in view-only mode: left alone'; Change = @{ Exists = $true; ViewOnly = $true }; Create = $false; Record = $null }
            @{ Name = 'from a USB stick'; Change = @{ DriveType = 'Removable' }; Create = $false; Record = $null }
            @{ Name = 'from a network drive'; Change = @{ DriveType = 'Network' }; Create = $false; Record = $null }
            @{ Name = 'view-only mode'; Change = @{ ViewOnly = $true }; Create = $false; Record = $null }
            @{ Name = 'demo mode'; Change = @{ Demo = $true }; Create = $false; Record = $null }
            @{ Name = 'rights from another account'; Change = @{ SameUser = $false }; Create = $false; Record = $null }
            @{ Name = 'no launcher next to the app'; Change = @{ Launcher = '' }; Create = $false; Record = $null }
            @{ Name = 'no icon'; Change = @{ Icon = '' }; Create = $false; Record = $null }
            @{ Name = 'from 1.0: made before, it opens the old .bat - turned to the .exe'; Change = @{ Done = 'created'; Exists = $true; Outdated = $true }; Create = $true; Record = 'created'; Retarget = $true }
            @{ Name = 'from 1.0, found before: turned too'; Change = @{ Done = 'found'; Exists = $true; Outdated = $true }; Create = $true; Record = 'created'; Retarget = $true }
            @{ Name = 'from 1.0, but from a USB stick'; Change = @{ Done = 'created'; Exists = $true; Outdated = $true; DriveType = 'Removable' }; Create = $false; Record = $null }
            @{ Name = 'from 1.0, but in view-only mode'; Change = @{ Done = 'created'; Exists = $true; Outdated = $true; ViewOnly = $true }; Create = $false; Record = $null }
            @{ Name = 'made before and up to date'; Change = @{ Done = 'created'; Exists = $true }; Create = $false; Record = $null }
        )) {
        It "$($case.Name): make = $($case.Create)" {
            $facts = $base.Clone()
            foreach ($key in $case.Change.Keys) { $facts[$key] = $case.Change[$key] }
            $plan = Get-DesktopShortcutPlan @facts
            $plan.Create | Should Be $case.Create
            $plan.Record | Should Be $case.Record
            $plan.Retarget | Should Be ([bool]$case.Retarget)
            if (-not $plan.Create) { $plan.Why | Should Not BeNullOrEmpty }
        }
    }
    It 'the old launcher: "Запустити PC Scanner.bat" of this folder only' {
        Test-OldLauncherTarget -Target 'C:\PC Scanner\Запустити PC Scanner.bat' -Root 'C:\PC Scanner' | Should Be $true
        Test-OldLauncherTarget -Target 'c:\pc scanner\Запустити PC Scanner.bat' -Root 'C:\PC Scanner\' | Should Be $true
        Test-OldLauncherTarget -Target 'D:\Other copy\Запустити PC Scanner.bat' -Root 'C:\PC Scanner' | Should Be $false
        Test-OldLauncherTarget -Target 'C:\PC Scanner\PC Scanner.exe' -Root 'C:\PC Scanner' | Should Be $false
        Test-OldLauncherTarget -Target 'C:\PC Scanner\Start.bat' -Root 'C:\PC Scanner' | Should Be $false
        Test-OldLauncherTarget -Target '' -Root 'C:\PC Scanner' | Should Be $false
    }
    It 'a network path, and this PC''s own disk, are told apart' {
        Get-AppDriveType -Root '\\server\share\PC Scanner' | Should Be 'Network'
        Get-AppDriveType -Root $env:SystemRoot | Should Be 'Fixed'
    }
    It 'the launcher it opens is "PC Scanner.exe" next to the app (not Start.bat, not the old .bat); none = $null' {
        $folder = Join-Path $TestDrive 'app'
        [void](New-Item -ItemType Directory -Path $folder)
        foreach ($name in 'Start.bat', 'Запустити PC Scanner.bat') { [IO.File]::WriteAllText((Join-Path $folder $name), '@echo off') }
        Get-AppLauncherPath -Root $folder | Should BeNullOrEmpty
        [IO.File]::WriteAllText((Join-Path $folder 'PC Scanner.exe'), 'MZ')
        Get-AppLauncherPath -Root $folder | Should Be (Join-Path $folder 'PC Scanner.exe')
    }
}

Describe 'Desktop shortcut: at the first start' {
    $desktop = Join-Path $TestDrive 'Desktop'
    [void](New-Item -ItemType Directory -Path $desktop)
    $app = Join-Path $TestDrive 'PC Scanner app'
    [void](New-Item -ItemType Directory -Path $app)
    $exe = Join-Path $app 'PC Scanner.exe'; [IO.File]::WriteAllText($exe, 'MZ')
    $startMenu = Join-Path $TestDrive 'Start Menu\Programs'
    [void](New-Item -ItemType Directory -Path $startMenu)
    Mock Get-AppLauncherPath { $exe }
    Mock Get-DesktopFolder { $desktop }
    Mock Get-StartMenuFolder { $startMenu }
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
        Remove-Item -LiteralPath (Join-Path $startMenu 'PC Scanner.lnk') -Force -ErrorAction SilentlyContinue
    }

    It 'makes it: "PC Scanner", opening the launcher, with the app''s icon and no console window in sight' {
        (Initialize-DesktopShortcut).Create | Should Be $true
        $path = Join-Path $desktop 'PC Scanner.lnk'
        Test-Path -LiteralPath $path | Should Be $true
        $shortcut = Read-DesktopShortcut -Path $path
        $shortcut.Target | Should Be $exe
        $shortcut.Folder | Should Be $app
        $shortcut.Icon | Should Be $script:Paths.AppIcon
        $shortcut.IconIndex | Should Be 0
        $shortcut.Show | Should Be 1          # the .exe has no window of its own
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
    It 'one that is already right (this .exe, this icon) is left as it is' {
        $link = Join-Path $desktop 'PC Scanner.lnk'
        New-DesktopShortcut -Path $link -Target $exe -Icon $script:Paths.AppIcon
        $before = (Get-Item -LiteralPath $link).LastWriteTimeUtc
        (Initialize-DesktopShortcut).Record | Should Be 'found'
        (Get-Item -LiteralPath $link).LastWriteTimeUtc | Should Be $before
        $script:SettingsExtra['desktopShortcut'] | Should Be 'found'
    }
    It 'the first start, with "PC Scanner" of another copy and the old blue icon there: that one is turned to this copy, green - still one' {
        $other = Join-Path $TestDrive 'PC-Scanner-1.0'
        [void](New-Item -ItemType Directory -Path $other -Force)
        $oldIcon = Join-Path $other 'pcscanner.ico'; Copy-Item -LiteralPath $script:Paths.AppIcon -Destination $oldIcon
        $link = Join-Path $desktop 'PC Scanner.lnk'
        New-DesktopShortcut -Path $link -Target (Join-Path $other 'Запустити PC Scanner.bat') -Icon $oldIcon
        $plan = Initialize-DesktopShortcut
        $plan.Create | Should Be $true
        $plan.Retarget | Should Be $true
        $shortcut = Read-DesktopShortcut -Path $link
        $shortcut.Target | Should Be $exe
        $shortcut.Folder | Should Be $app
        $shortcut.Icon | Should Be $script:Paths.AppIcon
        @(Get-ChildItem -LiteralPath $desktop -Filter '*.lnk').Count | Should Be 1
        $script:SettingsExtra['desktopShortcut'] | Should Be 'created'
        Assert-MockCalled Write-Log -Scope It -ParameterFilter { $Message -like '*brought up to date*' }
    }
    It 'the first start, with a "PC Scanner" shortcut PC Scanner cannot read: made anew, still one' {
        $link = Join-Path $desktop 'PC Scanner.lnk'
        [IO.File]::WriteAllText($link, 'not a shortcut')
        (Initialize-DesktopShortcut).Create | Should Be $true
        (Read-DesktopShortcut -Path $link).Target | Should Be $exe
        @(Get-ChildItem -LiteralPath $desktop -Filter '*.lnk').Count | Should Be 1
    }
    It 'the Start menu: a "PC Scanner" of another copy there is turned to this one too' {
        $link = Join-Path $startMenu 'PC Scanner.lnk'
        New-DesktopShortcut -Path $link -Target (Join-Path $TestDrive 'elsewhere\PC Scanner.exe') -Icon $script:Paths.AppIcon
        (Initialize-StartMenuShortcut).Retarget | Should Be $true
        (Read-DesktopShortcut -Path $link).Target | Should Be $exe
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

    It 'from 1.0: the shortcut to the old .bat opens PC Scanner.exe now, with the icon of now - although settings.json says "created"' {
        $old = Join-Path $app 'Запустити PC Scanner.bat'
        $link = Join-Path $desktop 'PC Scanner.lnk'
        $oldIcon = Join-Path $TestDrive 'old.ico'; Copy-Item -LiteralPath $script:Paths.AppIcon -Destination $oldIcon
        New-DesktopShortcut -Path $link -Target $old -Icon $oldIcon
        $script:SettingsExtra['desktopShortcut'] = 'created'
        $plan = Initialize-DesktopShortcut
        $plan.Create | Should Be $true
        $plan.Retarget | Should Be $true
        $shortcut = Read-DesktopShortcut -Path $link
        $shortcut.Target | Should Be $exe
        $shortcut.Folder | Should Be $app
        $shortcut.Icon | Should Be $script:Paths.AppIcon
        $shortcut.Show | Should Be 1
        $script:SettingsExtra['desktopShortcut'] | Should Be 'created'
        Assert-MockCalled Write-Log -Scope It -ParameterFilter { $Message -like '*now opens PC Scanner.exe*' }
        (Initialize-DesktopShortcut).Create | Should Be $false      # once: it opens the .exe now
    }
    It 'not the first start any more (settings.json says done): a shortcut to the .bat of another copy is left alone' {
        $other = Join-Path $TestDrive 'Other copy'
        [void](New-Item -ItemType Directory -Path $other -Force)
        $link = Join-Path $desktop 'PC Scanner.lnk'
        New-DesktopShortcut -Path $link -Target (Join-Path $other 'Запустити PC Scanner.bat') -Icon $script:Paths.AppIcon
        $script:SettingsExtra['desktopShortcut'] = 'created'
        (Initialize-DesktopShortcut).Create | Should Be $false
        (Read-DesktopShortcut -Path $link).Target | Should Be (Join-Path $other 'Запустити PC Scanner.bat')
    }
    It 'the Start menu gets "PC Scanner" too, once, opening the .exe with the icon' {
        (Initialize-StartMenuShortcut).Create | Should Be $true
        $shortcut = Read-DesktopShortcut -Path (Join-Path $startMenu 'PC Scanner.lnk')
        $shortcut.Target | Should Be $exe
        $shortcut.Icon | Should Be $script:Paths.AppIcon
        $script:SettingsExtra['startMenuShortcut'] | Should Be 'created'
        Remove-Item -LiteralPath (Join-Path $startMenu 'PC Scanner.lnk')
        (Initialize-StartMenuShortcut).Create | Should Be $false      # removed by the person: not made again
    }
    It 'the Start menu, from a USB stick, in view-only or demo mode: nothing' {
        foreach ($case in @(@{ Drive = 'Removable'; View = $false; Demo = $false }, @{ Drive = 'Network'; View = $false; Demo = $false }, @{ Drive = 'Fixed'; View = $true; Demo = $false }, @{ Drive = 'Fixed'; View = $false; Demo = $true })) {
            $global:TestDriveType = $case.Drive; $script:ViewOnlyMode = $case.View; $script:DemoMode = $case.Demo
            (Initialize-StartMenuShortcut).Create | Should Be $false
            Test-Path -LiteralPath (Join-Path $startMenu 'PC Scanner.lnk') | Should Be $false
            $script:SettingsExtra.Contains('startMenuShortcut') | Should Be $false
        }
    }
    It 'PC Scanner makes both at start (outside demo mode)' {
        $source = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'src\PCScanner.ps1'))
        $source | Should Match ([regex]::Escape('[void](Initialize-DesktopShortcut)'))
        $source | Should Match ([regex]::Escape('[void](Initialize-StartMenuShortcut)'))
    }
    It 'the real Start menu folder is this account''s Programs folder' {
        $script:RealStartMenu = [Environment]::GetFolderPath('Programs')
        $script:RealStartMenu | Should Match 'Start Menu\\Programs$'
    }

    It 'Cyrillic anywhere in the paths is kept whole, whatever the system''s code page' {
        $folder = Join-Path $TestDrive 'Мої програми\PC Scanner'
        [void](New-Item -ItemType Directory -Path $folder)
        $target = Join-Path $folder 'PC Scanner.exe'; [IO.File]::WriteAllText($target, 'MZ')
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
