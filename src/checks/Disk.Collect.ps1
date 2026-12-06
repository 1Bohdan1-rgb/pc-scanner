<#
    Data collection for the Disk check and the header disk bars. Read-only.
    Runs in the BACKGROUND worker (the Storage cmdlets take seconds to load the first time),
    so it may only use built-in cmdlets - nothing from PCScanner.ps1. Problems that should only
    be logged are returned in .Warnings; the rules live in Disk.ps1.
#>

# Drive letters on USB disks (skipped for now). Best effort: if Windows will not say, nothing is skipped.
function Get-UsbDriveLetters {
    param([System.Collections.Generic.List[string]]$Warnings)
    try {
        $usbDisks = @(Get-Disk -ErrorAction Stop | Where-Object { [string]$_.BusType -eq 'USB' } | ForEach-Object { $_.Number })
        if ($usbDisks.Count -eq 0) { return }
        Get-Partition -ErrorAction Stop |
            Where-Object { $_.DriveLetter -and $usbDisks -contains $_.DiskNumber } |
            ForEach-Object { "$($_.DriveLetter):" }
    }
    catch {
        if ($Warnings) { $Warnings.Add("USB disk detection unavailable, all fixed drives are shown: $($_.Exception.Message)") }
    }
}

# Disk number -> drive letters on it, e.g. @{ '0' = 'C:, D:' }. Best effort.
function Get-DriveLettersByDisk {
    param([System.Collections.Generic.List[string]]$Warnings)
    $map = @{}
    try {
        foreach ($partition in @(Get-Partition -ErrorAction Stop | Where-Object { $_.DriveLetter })) {
            $key = [string]$partition.DiskNumber
            $letter = "$($partition.DriveLetter):"
            $map[$key] = if ($map[$key]) { "$($map[$key]), $letter" } else { $letter }
        }
    }
    catch {
        if ($Warnings) { $Warnings.Add("Partition list unavailable: $($_.Exception.Message)") }
    }
    return $map
}

# Local fixed drives. Throws if Windows cannot be queried.
# Partition GPT types that never hold user data: EFI system, Microsoft reserved, Windows recovery.
$script:NonDataGptTypes = @('{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}', '{e3c9e316-0b5c-4db8-817d-f92df00215ae}', '{de94bba4-06d1-4d40-a16a-bfd50179d6ac}')
# MBR partition types of the same kind: 0x27 Windows recovery (WinRE), 0x12 OEM configuration / diagnostics / recovery.
$script:NonDataMbrTypes = @(0x27, 0x12)
# Labels of service partitions. Any size: Windows / OEM names that never mean user data.
$script:ServiceLabelPattern = '^\s*(system|boot|efi|esp|oem)\s*$|\b(recovery|restore|winre|winretools|system reserved)\b'
# Only up to $script:ServiceLabelMaxGB: words a user may also give a real data drive ("Images" for photos).
$script:ImageLabelPattern = '\b(images?|factory|push.?button.?reset|oem)\b'
$script:ServiceLabelMaxGB = 64

<#
    What a fixed drive letter really is - only 'data' drives get the free-space rules:
      data      a normal partition with user data (the Windows drive always counts as data)
      system    EFI / reserved / recovery / OEM image partition (by partition type, its "no drive letter by default"
                attribute or its usual label)
      virtual   no partition behind the letter (Google Drive, RAM disk, subst, VeraCrypt) or a mounted VHD
      small     a partition smaller than disk.minDataDriveGB (OEM tools, old boot partitions)
#>
function Get-VolumeKind {
    param([string]$Drive, [double]$SizeGB, [string]$Label, $Partition, [bool]$PartitionsKnown, [string]$BusType,
        [string]$SystemDrive = $env:SystemDrive, [double]$MinDataGB = 8)
    if ($Drive -eq $SystemDrive) { return 'data' }
    if ($Partition) {
        if ($script:NonDataGptTypes -contains ([string]$Partition.GptType).ToLower() -or [string]$Partition.Type -in 'System', 'Reserved', 'Recovery' -or $Partition.IsSystem -or $Partition.IsHidden) { return 'system' }
        if ($null -ne $Partition.MbrType -and $script:NonDataMbrTypes -contains [int]$Partition.MbrType) { return 'system' }
        # recovery / image partitions are marked so Windows gives them no letter; one was given later by hand or a tool
        if ($Partition.NoDefaultDriveLetter -eq $true) { return 'system' }
        if ($BusType -in 'File Backed Virtual', 'Virtual') { return 'virtual' }
    }
    elseif ($PartitionsKnown) { return 'virtual' }
    if ($Label -match $script:ServiceLabelPattern) { return 'system' }
    if ($SizeGB -le $script:ServiceLabelMaxGB -and $Label -match $script:ImageLabelPattern) { return 'system' }
    if ($SizeGB -lt $MinDataGB) { return 'small' }
    return 'data'
}

function Get-LocalVolumes {
    param([System.Collections.Generic.List[string]]$Warnings, [double]$MinDataGB = 8)
    $usb = @(Get-UsbDriveLetters -Warnings $Warnings)
    # partitions by drive letter (works without Administrator); unknown = every letter is treated as data
    $partitions = @{}; $busTypes = @{}; $known = $false
    try {
        foreach ($p in @(Get-Partition -ErrorAction Stop | Where-Object { $_.DriveLetter -and [char]$_.DriveLetter -ne [char]0 })) { $partitions["$($p.DriveLetter):"] = $p }
        $known = $true
        foreach ($d in @(Get-Disk -ErrorAction Stop)) { $busTypes[[int]$d.Number] = [string]$d.BusType }
    }
    catch { if ($Warnings) { $Warnings.Add("Partition types unavailable, every drive counts as a data drive: $($_.Exception.Message)") } }
    foreach ($disk in @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction Stop)) {
        if (-not $disk.Size -or $usb -contains $disk.DeviceID) { continue }
        $partition = $partitions[[string]$disk.DeviceID]
        # Exact values: the limits are compared unrounded (9.96 GB is below 10 GB); texts show 1 decimal.
        [pscustomobject]@{
            drive       = $disk.DeviceID
            label       = [string]$disk.VolumeName
            sizeGB      = $disk.Size / 1GB
            freeGB      = $disk.FreeSpace / 1GB
            freePercent = 100 * $disk.FreeSpace / $disk.Size
            system      = $disk.DeviceID -eq $env:SystemDrive      # the Windows drive: the stricter free-space rules
            kind        = Get-VolumeKind -Drive $disk.DeviceID -SizeGB ($disk.Size / 1GB) -Label ([string]$disk.VolumeName) -Partition $partition `
                -PartitionsKnown $known -BusType $(if ($partition) { $busTypes[[int]$partition.DiskNumber] }) -MinDataGB $MinDataGB
        }
    }
}

# ============================================================================
#  "What's taking up disk space" panel (src\space\DiskUsage.ps1): installed programs and quick sizes.
#  Read-only. Part of the disk facts, so a remote or agent scan brings the sizes along too.
# ============================================================================
$script:UninstallKeys = @(
    @{ Hive = 'HKLM'; Root = [Microsoft.Win32.RegistryHive]::LocalMachine; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' }
    @{ Hive = 'HKLM32'; Root = [Microsoft.Win32.RegistryHive]::LocalMachine; Path = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' }
    @{ Hive = 'HKCU'; Root = [Microsoft.Win32.RegistryHive]::CurrentUser; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' }
)

# One Uninstall entry (its values, as read from the registry or faked by a test) -> a program, or nothing when it is
# not one the person installed: no name, a Windows update (KB...), a part of another program, or hidden by its maker.
function ConvertTo-InstalledProgram {
    param([Parameter(Mandatory)]$Entry, [string]$KeyName, [string]$Hive)
    $name = ([string]$Entry.DisplayName).Trim()
    if (-not $name) { return }
    if ($KeyName -match '^KB\d+' -or $name -match '\bKB\d{6,8}\b') { return }
    if ([string]$Entry.ReleaseType -match 'Update|Hotfix' -or [string]$Entry.ParentKeyName) { return }
    if ([string]$Entry.SystemComponent -eq '1') { return }
    $kb = [long]0
    if (-not [long]::TryParse([string]$Entry.EstimatedSize, [ref]$kb) -or $kb -lt 0) { $kb = 0 }   # KB; missing for many programs
    $location = ([string]$Entry.InstallLocation).Trim().Trim('"').Trim()
    if ($location.Length -gt 3) { $location = $location.TrimEnd('\') }
    [pscustomobject]@{
        Name            = $name
        Publisher       = ([string]$Entry.Publisher).Trim()
        Bytes           = $kb * 1KB
        InstallLocation = $location
        Uninstall       = ([string]$Entry.UninstallString).Trim()
        QuietUninstall  = ([string]$Entry.QuietUninstallString).Trim()
        Hive            = $Hive
        Key             = $KeyName
    }
}

# Every installed program from the three Uninstall keys. The same program listed twice is kept once.
# The per-user key is that of the person signed in at the PC ($User from Get-SignedInUser), not of the scan's account.
function Get-InstalledPrograms {
    param($User)
    $seen = @{}
    foreach ($place in $script:UninstallKeys) {
        $root = $place.Root
        $path = $place.Path
        $view = [Microsoft.Win32.RegistryView]::Registry64
        if ($place.Hive -eq 'HKCU') {
            $view = [Microsoft.Win32.RegistryView]::Default
            if ($User -and $User.Sid -and -not $User.IsProcessUser) { $root = [Microsoft.Win32.RegistryHive]::Users; $path = "$($User.Sid)\$path" }
        }
        $base = $null
        try {
            $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($root, $view)
            $key = $base.OpenSubKey($path)
            if (-not $key) { continue }
            foreach ($subName in $key.GetSubKeyNames()) {
                $sub = $null
                try {
                    $sub = $key.OpenSubKey($subName)
                    if (-not $sub) { continue }
                    $entry = @{}
                    foreach ($value in 'DisplayName', 'Publisher', 'EstimatedSize', 'InstallLocation', 'UninstallString', 'QuietUninstallString', 'ReleaseType', 'ParentKeyName', 'SystemComponent') {
                        $entry[$value] = $sub.GetValue($value)
                    }
                    $program = ConvertTo-InstalledProgram -Entry ([pscustomobject]$entry) -KeyName $subName -Hive $place.Hive
                    if (-not $program) { continue }
                    $id = '{0}|{1}' -f $program.Name.ToLowerInvariant(), $program.InstallLocation.ToLowerInvariant()
                    if (-not $seen.ContainsKey($id) -or $seen[$id].Bytes -lt $program.Bytes) { $seen[$id] = $program }
                }
                catch { }
                finally { if ($sub) { $sub.Close() } }
            }
            $key.Close()
        }
        finally { if ($base) { $base.Close() } }
    }
    @($seen.Values)
}

# Size of a folder with everything in it, within a time budget. Links are not followed.
# Complete = $false: the budget ran out and Bytes is what was counted so far.
function Measure-FolderQuick {
    param([string]$Path, [int]$BudgetMs = 1500)
    $result = [pscustomobject]@{ Path = $Path; Exists = $false; Bytes = [long]0; Complete = $false }
    if (-not $Path -or -not [IO.Directory]::Exists($Path)) { return $result }
    $result.Exists = $true
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $stack = New-Object System.Collections.Generic.Stack[IO.DirectoryInfo]
    $stack.Push((New-Object IO.DirectoryInfo $Path))
    while ($stack.Count) {
        if ($clock.ElapsedMilliseconds -gt $BudgetMs) { return $result }
        try {
            foreach ($entry in $stack.Pop().EnumerateFileSystemInfos()) {
                if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                if ($entry -is [IO.DirectoryInfo]) { $stack.Push($entry) } else { $result.Bytes += $entry.Length }
            }
        }
        catch { }      # a folder that cannot be read is left out
    }
    $result.Complete = $true
    $result
}

<#
    Programs     every installed program (see ConvertTo-InstalledProgram); Bytes = 0 when it does not say its size
    Temp         the temporary files folder            } { Path, Exists, Bytes, Complete }
    Recycle      the Recycle Bin on the Windows drive  } of the person signed in at the PC (Get-SignedInUser),
    Downloads    the Downloads folder, also when moved } also when the scan runs as another account
#>
function Get-DiskUsageFacts {
    param([int]$BudgetMs = 1500)
    $warnings = New-Object System.Collections.Generic.List[string]
    $user = Get-SignedInUser
    $programs = @()
    try { $programs = @(Get-InstalledPrograms -User $user) }
    catch { $warnings.Add("Installed programs not read: $($_.Exception.GetType().Name)") }
    $local = Get-UserShellFolder -User $user -Name 'Local AppData'
    $temp = if ($local) { Join-Path $local 'Temp' } else { $null }
    [pscustomobject]@{
        SystemDrive = $env:SystemDrive
        Programs    = $programs
        Temp        = Measure-FolderQuick -Path $temp -BudgetMs $BudgetMs
        Recycle     = Measure-FolderQuick -Path (Join-Path "$env:SystemDrive\`$Recycle.Bin" $user.Sid) -BudgetMs $BudgetMs
        Downloads   = Measure-FolderQuick -Path (Get-UserShellFolder -User $user -Name '{374DE290-123F-4565-9164-39C4925E467B}') -BudgetMs $BudgetMs
        Warnings    = $warnings
    }
}

<#
    Volumes    free space per local drive
    Physical   one entry per physical disk (USB skipped): health, type, drives on it and - when
               Windows allows it (usually admin only) - Reliability (temperature / wear)
    Errors     part -> message for parts that could not run ('space', 'health')
    Warnings   things to log only (e.g. temperature/wear not available)
    Usage      programs and quick sizes for the "What's taking up disk space" panel (Get-DiskUsageFacts), $null if not read
#>
# USB sticks and disks, SD / MMC cards (also in a built-in card reader) and FireWire disks: not this PC's own disks.
# Their health is not judged here (the Hardware check counts their errors as an outside disk's). Same list as
# Get-DiskSmartFacts in Hardware.Collect.ps1.
function Test-ExternalBusType {
    param([string]$BusType)
    $BusType -in 'USB', 'SD', 'MMC', '1394'
}

function Get-DiskFacts {
    param([double]$MinDataGB = 8)
    $warnings = New-Object System.Collections.Generic.List[string]
    $facts = [pscustomobject]@{ Volumes = @(); Physical = @(); Errors = @{}; Warnings = $warnings; WuCacheBytes = $null; Usage = $null }

    try { $facts.Volumes = @(Get-LocalVolumes -Warnings $warnings -MinDataGB $MinDataGB) }
    catch { $facts.Errors['space'] = $_.Exception.Message }

    try {
        $facts.Usage = Get-DiskUsageFacts -BudgetMs 1000
        foreach ($w in $facts.Usage.Warnings) { $warnings.Add($w) }
    }
    catch { $warnings.Add("Disk usage panel facts not read: $($_.Exception.GetType().Name)") }

    # Size of Windows Update's download cache: decides whether "Clean Windows Update download cache" is offered.
    # $null when it cannot be read completely (usually: not running as Administrator).
    # At most 3 s (slow HDD, huge cache): the free-space verdict must not time out because of it.
    try {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $stack = New-Object System.Collections.Generic.Stack[IO.DirectoryInfo]
        $stack.Push((New-Object IO.DirectoryInfo (Join-Path $env:windir 'SoftwareDistribution\Download')))
        $bytes = [long]0
        while ($stack.Count) {
            if ($clock.ElapsedMilliseconds -gt 3000) { throw 'took longer than 3 s' }
            foreach ($entry in $stack.Pop().EnumerateFileSystemInfos()) {          # throws "Access denied" without admin
                if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                if ($entry -is [IO.DirectoryInfo]) { $stack.Push($entry) } else { $bytes += $entry.Length }
            }
        }
        $facts.WuCacheBytes = $bytes
    }
    catch { $warnings.Add("Windows Update download cache size not measured: $($_.Exception.Message)") }

    try {
        $physicalDisks = @(Get-PhysicalDisk -ErrorAction Stop | Where-Object { -not (Test-ExternalBusType -BusType ([string]$_.BusType)) })
        $letters = Get-DriveLettersByDisk -Warnings $warnings
        $facts.Physical = @(foreach ($pd in $physicalDisks) {
                $id = [string]$pd.DeviceId
                $reliability = $null
                try {
                    $counter = $pd | Get-StorageReliabilityCounter -ErrorAction Stop
                    if ($counter) {
                        $reliability = [pscustomobject]@{
                            Temperature    = $counter.Temperature
                            TemperatureMax = $counter.TemperatureMax
                            Wear           = $counter.Wear
                            PowerOnHours   = $counter.PowerOnHours
                        }
                    }
                }
                catch {
                    $warnings.Add("Disk $id temperature/wear not available (skipped): $($_.Exception.Message)")
                }
                [pscustomobject]@{
                    Id          = $id
                    Name        = [string]$pd.FriendlyName
                    MediaType   = [string]$pd.MediaType
                    BusType     = [string]$pd.BusType
                    Health      = [string]$pd.HealthStatus
                    Status      = (@($pd.OperationalStatus) -join ', ')
                    SizeGB      = [math]::Round($pd.Size / 1GB)
                    Drives      = $letters[$id]
                    Reliability = $reliability
                }
            })
    }
    catch {
        $facts.Errors['health'] = $_.Exception.Message
    }
    return $facts
}
