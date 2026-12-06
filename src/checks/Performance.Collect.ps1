<#
    Data collection for the Performance check. Read-only, BACKGROUND worker, built-in only.
    PRIVACY: only process / program names leave this file - never command lines or file paths.
    Language independent: CIM classes, process times and powercfg GUIDs (no localized counter names).
#>

# Startup locations: where Windows keeps the item, and where Task Manager keeps its on/off state.
$script:StartupLocations = [ordered]@{
    'HKCU-Run'       = @{ Source = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';             Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    'HKLM-Run'       = @{ Source = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run';             Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    'HKLM-Run32'     = @{ Source = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
    'User-Startup'   = @{ Folder = 'Startup';       Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
    'Common-Startup' = @{ Folder = 'CommonStartup'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
}

# Driver / hardware vendors: their startup helpers belong to the hardware and are never offered for disabling.
$script:DriverVendors = 'Intel|Realtek|NVIDIA|Advanced Micro Devices|\bAMD\b|Synaptics|ELAN|Dolby|Waves|Conexant|Cirrus|IDT|Qualcomm|MediaTek|Broadcom|Alps|Cypress|Tobii|Micro-Star|ASUSTeK|Dell|HP Inc|Hewlett|Lenovo|Acer'

<#
    "system" = Windows security (Defender / Security Center), a driver vendor's helper, or a Microsoft program
    inside the Windows folder. Microsoft apps elsewhere (OneDrive, Teams, Edge) are normal apps.
#>
function Get-StartupItemKind {
    param([string]$Name, [string]$Company, [string]$Path, [string]$WindowsDir = $env:windir)
    if ($Name -match '^(SecurityHealth|Windows Defender|WindowsDefender)') { return 'system' }
    if ($Company -match 'Microsoft' -and $Path -and $Path.StartsWith($WindowsDir, [StringComparison]::OrdinalIgnoreCase)) { return 'system' }
    if ($Company -match $script:DriverVendors) { return 'system' }
    return 'app'
}

# On / off as Task Manager stores it: no value = on; first byte even = on, odd = off.
function Test-StartupApproved {
    param($Bytes)
    if ($null -eq $Bytes -or -not @($Bytes).Count) { return $true }
    return (([int]@($Bytes)[0]) % 2) -eq 0
}

# The program a startup command runs (for its company name only; never returned).
function Get-CommandExecutable {
    param([string]$Command)
    $text = [Environment]::ExpandEnvironmentVariables(([string]$Command).Trim())
    if ($text -match '^"([^"]+)"') { return $Matches[1] }
    if ($text -match '^(.+?\.(exe|com|bat|cmd))(\s|$)') { return $Matches[1] }
    return ($text -split '\s+')[0]
}

# ============================================================================
#  Store apps: they do not use the Run keys or Startup folders
# ============================================================================
# A package declares its startup tasks in AppxManifest.xml; Windows keeps the current state per task in the registry:
# SystemAppData\<package family>\<task id>, value State (Windows' StartupTaskState: 2 and 4 = on, 0, 1 and 3 = off).
$script:AppModelSubKey = 'Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel'

function Test-StoreTaskEnabled {
    param($State, [bool]$ManifestEnabled)
    if ($null -eq $State) { return $ManifestEnabled }     # never changed: what the app declares
    return [int]$State -in 2, 4
}

# Package full name "Name_Version_Arch_Resource_PublisherId" -> name and family "Name_PublisherId".
# The publisher ID comes from the signing certificate: these two are Microsoft's and Windows' own.
function Get-StorePackageParts {
    param([string]$FullName)
    $parts = $FullName -split '_'
    [pscustomobject]@{
        Name      = $parts[0]
        Family    = '{0}_{1}' -f $parts[0], $parts[-1]
        Publisher = $(if ($parts[-1] -in '8wekyb3d8bbwe', 'cw5n1h2txyewy') { 'Microsoft Corporation' } else { '' })
    }
}

# The startup tasks and the names a manifest declares. Pure.
function ConvertFrom-StoreManifest {
    param([string]$Text)
    if (-not $Text -or $Text -notmatch 'StartupTask') { return }
    [xml]$xml = $Text
    $properties = $xml.SelectSingleNode('//*[local-name()="Properties"]')
    $package = if ($properties) { $properties.SelectSingleNode('*[local-name()="DisplayName"]') }
    $publisher = if ($properties) { $properties.SelectSingleNode('*[local-name()="PublisherDisplayName"]') }
    foreach ($task in @($xml.SelectNodes('//*[local-name()="StartupTask"]'))) {
        [pscustomobject]@{
            TaskId      = [string]$task.GetAttribute('TaskId')
            TaskName    = [string]$task.GetAttribute('DisplayName')
            Enabled     = [string]$task.GetAttribute('Enabled') -eq 'true'
            PackageName = Get-ValueOrNull $(if ($package) { [string]$package.InnerText })
            Publisher   = Get-ValueOrNull $(if ($publisher) { [string]$publisher.InnerText })
        }
    }
}

# "ms-resource:AppName" -> what Windows needs to look it up in the package. Pure. Other text: $null.
function Get-StoreResourceReference {
    param([string]$Text, [string]$FullName, [string]$PackageName)
    if ($Text -notmatch '^ms-resource:(.*)$') { return $null }
    $key = $Matches[1]
    if ($key -like '//*') { return '@{{{0}?{1}}}' -f $FullName, $Text }
    if ($key -like '/*') { return '@{{{0}?ms-resource://{1}{2}}}' -f $FullName, $PackageName, $key }
    if ($key -like 'Resources/*') { return '@{{{0}?ms-resource://{1}/{2}}}' -f $FullName, $PackageName, $key }
    '@{{{0}?ms-resource://{1}/Resources/{2}}}' -f $FullName, $PackageName, $key
}

# Windows looks the text up in the language of its user. The only part that needs a Windows function: compiled once, when a name needs it.
function Resolve-StoreText {
    param([string]$Text, [string]$FullName, [string]$PackageName)
    if (-not $Text) { return $null }
    $reference = Get-StoreResourceReference -Text $Text -FullName $FullName -PackageName $PackageName
    if (-not $reference) { return $Text }
    try {
        if (-not ('PcScanner.StoreText' -as [type])) {
            Add-Type -Namespace PcScanner -Name StoreText -ErrorAction Stop -MemberDefinition '[DllImport("shlwapi.dll", CharSet = CharSet.Unicode)] public static extern int SHLoadIndirectString(string source, System.Text.StringBuilder output, int size, IntPtr reserved);'
        }
        $buffer = New-Object Text.StringBuilder 512
        if ([PcScanner.StoreText]::SHLoadIndirectString($reference, $buffer, 512, [IntPtr]::Zero) -eq 0 -and $buffer.Length) { return $buffer.ToString() }
    }
    catch { }
    $null
}

<#
    Startup items from the packages and the task states. Pure, apart from -Resolve (a name lookup).
    Packages: FullName, Root, DisplayName (from the registry), Manifest (text, or empty when it could not be read).
    An old version of a package can still be registered: every task is listed once. A state without a declared task
    (no manifest to read) is listed under the package's own name; a state whose package is gone is a leftover.
#>
function ConvertTo-StoreStartupItems {
    param([object[]]$Packages, [hashtable]$States, [scriptblock]$Resolve = { param($Text, $FullName, $PackageName) $Text })
    $seen = @{}
    $byFamily = @{}
    $ordered = @($Packages | Where-Object { $_ } | Sort-Object FullName -Descending)
    foreach ($package in $ordered) {
        $parts = Get-StorePackageParts -FullName $package.FullName
        if (-not $byFamily.ContainsKey($parts.Family)) { $byFamily[$parts.Family] = $package }
        foreach ($task in @(ConvertFrom-StoreManifest -Text $package.Manifest)) {
            $key = "$($parts.Family)|$($task.TaskId)"
            if ($seen[$key]) { continue }
            $seen[$key] = $true
            $name = & $Resolve $task.TaskName $package.FullName $parts.Name
            if (-not $name) { $name = & $Resolve $task.PackageName $package.FullName $parts.Name }
            if (-not $name) { $name = ($parts.Name -split '\.')[-1] }
            $company = & $Resolve $task.Publisher $package.FullName $parts.Name
            [pscustomobject]@{
                Name     = [string]$name
                Location = 'Store-App'
                Enabled  = Test-StoreTaskEnabled -State $States[$key] -ManifestEnabled $task.Enabled
                Kind     = Get-StartupItemKind -Name $name -Company ([string]$company) -Path $package.Root
                Company  = [string]$company
            }
        }
    }
    foreach ($key in @($States.Keys | Sort-Object)) {
        if ($seen[$key]) { continue }
        $family = ($key -split '\|')[0]
        $package = $byFamily[$family]
        if (-not $package) { continue }
        $parts = Get-StorePackageParts -FullName $package.FullName
        $name = & $Resolve $package.DisplayName $package.FullName $parts.Name
        if (-not $name) { $name = ($parts.Name -split '\.')[-1] }
        [pscustomobject]@{
            Name     = [string]$name
            Location = 'Store-App'
            Enabled  = Test-StoreTaskEnabled -State $States[$key] -ManifestEnabled $false
            Kind     = Get-StartupItemKind -Name $name -Company $parts.Publisher -Path $package.Root
            Company  = $parts.Publisher
        }
    }
}

function Get-StoreStartupItems {
    param($User = (Get-SignedInUser))
    $appModel = "$(Get-UserClassesPath -User $User)\$script:AppModelSubKey"
    $packages = foreach ($key in @(Get-ChildItem -LiteralPath "$appModel\Repository\Packages" -ErrorAction Stop)) {
        $values = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
        if (-not $values -or -not $values.PackageRootFolder) { continue }
        $manifest = $null
        try { $manifest = [IO.File]::ReadAllText((Join-Path $values.PackageRootFolder 'AppxManifest.xml')) } catch { }     # old versions leave no file
        [pscustomobject]@{ FullName = $key.PSChildName; Root = [string]$values.PackageRootFolder; DisplayName = [string]$values.DisplayName; Manifest = $manifest }
    }
    $states = @{}
    foreach ($family in @(Get-ChildItem -LiteralPath "$appModel\SystemAppData" -ErrorAction SilentlyContinue)) {
        foreach ($task in @(Get-ChildItem -LiteralPath $family.PSPath -ErrorAction SilentlyContinue)) {
            $state = (Get-ItemProperty -LiteralPath $task.PSPath -Name State -ErrorAction SilentlyContinue).State
            if ($null -ne $state) { $states["$($family.PSChildName)|$($task.PSChildName)"] = $state }
        }
    }
    ConvertTo-StoreStartupItems -Packages @($packages) -States $states -Resolve { param($Text, $FullName, $PackageName) Resolve-StoreText -Text $Text -FullName $FullName -PackageName $PackageName }
}

# Read for the user at the screen (Get-SignedInUser), not for the account the scan runs as.
function Get-StartupItems {
    param($User = (Get-SignedInUser))
    $shell = $null
    foreach ($id in $script:StartupLocations.Keys) {
        $location = $script:StartupLocations[$id]
        $approved = $null
        try { $approved = Get-ItemProperty -Path (Resolve-UserRegistryPath -Path $location.Approved -User $User) -ErrorAction Stop } catch { }
        $entries = @()
        if ($location.Source) {
            try {
                $values = Get-ItemProperty -Path (Resolve-UserRegistryPath -Path $location.Source -User $User) -ErrorAction Stop
                $entries = @($values.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object { @{ Name = $_.Name; Command = [string]$_.Value } })
            }
            catch { }
        }
        else {
            $folder = Get-StartupFolderPath -Folder $location.Folder -User $User
            if ($folder -and (Test-Path -LiteralPath $folder)) {
                $entries = @(Get-ChildItem -LiteralPath $folder -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | ForEach-Object {
                        $target = $_.FullName
                        if ($_.Extension -eq '.lnk') {
                            try { if (-not $shell) { $shell = New-Object -ComObject WScript.Shell }; $target = $shell.CreateShortcut($_.FullName).TargetPath } catch { }
                        }
                        @{ Name = $_.Name; Command = $target }
                    })
            }
        }
        foreach ($entry in $entries) {
            $path = Get-CommandExecutable -Command $entry.Command
            $company = $null
            try { if ($path -and (Test-Path -LiteralPath $path)) { $company = [Diagnostics.FileVersionInfo]::GetVersionInfo($path).CompanyName } } catch { }
            $bytes = if ($approved) { $approved.($entry.Name) } else { $null }
            [pscustomobject]@{
                Name     = $entry.Name
                Location = $id
                Enabled  = Test-StartupApproved -Bytes $bytes
                Kind     = Get-StartupItemKind -Name $entry.Name -Company ([string]$company) -Path $path
                Company  = [string]$company
            }
        }
    }
    # A problem with the Store apps must not hide the others.
    try { Get-StoreStartupItems -User $User } catch { }
}

# Memory per program (all its processes together): name, MB and how many processes. Pure.
function Select-TopMemoryPrograms {
    param([object[]]$Processes, [int]$Count)
    @($Processes | Group-Object -Property ProcessName | ForEach-Object {
            [pscustomobject]@{ Name = $_.Name; MB = [double][math]::Round((($_.Group | Measure-Object -Property WorkingSet64 -Sum).Sum) / 1MB); Count = $_.Count }
        } | Sort-Object MB -Descending | Select-Object -First $Count)
}

# CPU time used so far, per running process. Unreadable = how many Windows did not allow (protected ones, without admin).
function Get-ProcessCpuSnapshot {
    $times = @{}; $unreadable = 0
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        try { $times[$p.Id] = @{ Name = $p.ProcessName; Cpu = $p.TotalProcessorTime.TotalSeconds } } catch { $unreadable++ }
    }
    [pscustomobject]@{ Times = $times; Unreadable = $unreadable }
}

# Share of the whole processor per program between two snapshots. Pure. Only processes in both count; Idle does not.
function Select-TopCpuPrograms {
    param([hashtable]$Before, [hashtable]$After, [double]$Seconds, [int]$Cores, [int]$Count)
    $used = @{}
    foreach ($id in $After.Keys) {
        if (-not $Before.ContainsKey($id) -or $After[$id].Name -eq 'Idle') { continue }
        $used[$After[$id].Name] = [double]$used[$After[$id].Name] + ($After[$id].Cpu - $Before[$id].Cpu)
    }
    @($used.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Name = $_.Key; Percent = [double][math]::Round(100 * $_.Value / ($Seconds * $Cores), 1) } } |
        Where-Object { $_.Percent -gt 0 } | Sort-Object Percent -Descending | Select-Object -First $Count)
}

# Size of the two temp folders, at most 3 s; Partial = not everything could be read. Denied = because access was refused
# (Partial without it: the time ran out or another error - nothing to do with rights).
function Measure-TempSize {
    param($User = (Get-SignedInUser))
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $bytes = [long]0; $partial = $false; $denied = $false
    $local = Get-UserShellFolder -User $User -Name 'Local AppData'
    foreach ($root in @($(if ($local) { Join-Path $local 'Temp' }), (Join-Path $env:windir 'Temp') | Where-Object { $_ })) {
        $stack = New-Object System.Collections.Generic.Stack[IO.DirectoryInfo]
        if ([IO.Directory]::Exists($root)) { $stack.Push((New-Object IO.DirectoryInfo $root)) }
        while ($stack.Count) {
            if ($clock.ElapsedMilliseconds -gt 3000) { $partial = $true; break }
            try { $entries = @($stack.Pop().EnumerateFileSystemInfos()) }
            catch {
                $partial = $true
                if ($_.Exception.GetBaseException() -is [UnauthorizedAccessException]) { $denied = $true }
                continue
            }
            foreach ($entry in $entries) {
                if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                if ($entry -is [IO.DirectoryInfo]) { $stack.Push($entry) } else { $bytes += $entry.Length }
            }
        }
    }
    [pscustomobject]@{ Bytes = $bytes; Partial = $partial; Denied = $denied }
}

# The Fast Startup switch, whether hibernation exists (Fast Startup needs it) and a group policy, as numbers / yes-no.
function Get-FastStartupFacts {
    $session = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -ErrorAction SilentlyContinue
    $power = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -ErrorAction SilentlyContinue
    $policy = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' -ErrorAction SilentlyContinue
    $hibernate = if ($power) { $power.HibernateEnabled }
    [pscustomobject]@{
        Setting   = Get-ValueOrNull $(if ($session) { $session.HiberbootEnabled })
        Hibernate = $null -eq $hibernate -or [int]$hibernate -ne 0
        Policy    = Get-ValueOrNull $(if ($policy) { $policy.HiberbootEnabled })
    }
}

# The last time the PC was switched on with Fast Startup (Kernel-Boot 27, boot type 1 = "hybrid boot"): with Fast
# Startup a shut down saves Windows like hibernation, so LastBootUpTime does not move. $null = none in the log.
function Get-LastFastBoot {
    try {
        $boots = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Boot'; Id = 27 } -MaxEvents 50 -ErrorAction Stop)
    }
    catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return $null }
        throw
    }
    $fast = @($boots | Where-Object { @($_.Properties).Count -and [int]$_.Properties[0].Value -eq 1 } | Sort-Object TimeCreated -Descending)
    if ($fast.Count) { $fast[0].TimeCreated } else { $null }
}

# How often Windows reported running low on memory (Resource-Exhaustion-Detector 2004) in the last -Days. A count only.
function Get-LowMemoryEventCount {
    param([int]$Days = 7)
    try {
        @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Resource-Exhaustion-Detector'; Id = 2004; StartTime = (Get-Date).AddDays(-$Days) } -MaxEvents 200 -ErrorAction Stop).Count
    }
    catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return 0 }
        throw
    }
}

<#
    Boot, RAM (+ top 5 by memory, + Windows' own low-memory reports), CPU over -SampleSeconds (+ top 5 by CPU), startup items, power plan,
    page file, temp size, Fast Startup. Every part has its own error field, so one failing part does not hide the others.
#>
function Get-PerformanceFacts {
    param([int]$SampleSeconds = 5, [int]$LowMemoryDays = 7)
    $facts = [pscustomobject]@{
        Now = Get-Date; BootTime = $null; MemoryKB = $null; FreeKB = $null; CommitLimitKB = $null; CommitFreeKB = $null; TopMemory = @()
        LastFastBoot = $null; LowMemoryEvents = $null; CpuPercent = $null; TopCpu = @(); Startup = @(); PowerPlan = $null; IsLaptop = $false; OnAC = $null
        PagefileMB = $null; PagefileAuto = $null; Temp = $null; FastStartup = $null; SystemDrive = $env:SystemDrive; Errors = @{}
    }
    try { $facts.FastStartup = Get-FastStartupFacts } catch { $facts.Errors['faststartup'] = $_.Exception.Message }
    try { $facts.LastFastBoot = Get-LastFastBoot } catch { $facts.Errors['fastboot'] = $_.Exception.Message }
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $facts.BootTime = $os.LastBootUpTime
        $facts.MemoryKB = [double]$os.TotalVisibleMemorySize; $facts.FreeKB = [double]$os.FreePhysicalMemory
        $facts.CommitLimitKB = [double]$os.TotalVirtualMemorySize; $facts.CommitFreeKB = [double]$os.FreeVirtualMemory
    }
    catch { $facts.Errors['memory'] = $_.Exception.Message }

    try { $facts.LowMemoryEvents = Get-LowMemoryEventCount -Days $LowMemoryDays } catch { $facts.Errors['lowmemory'] = $_.Exception.Message }

    # memory per program (all its processes together): name + MB only
    try { $facts.TopMemory = @(Select-TopMemoryPrograms -Processes @(Get-Process -ErrorAction Stop) -Count 5) }
    catch { $facts.Errors['processes'] = $_.Exception.Message }

    # CPU: total from the processor counter class, per program from process CPU time over the same window
    try {
        $before = Get-ProcessCpuSnapshot
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $samples = New-Object System.Collections.Generic.List[double]
        for ($i = 0; $i -lt $SampleSeconds; $i++) {
            Start-Sleep -Milliseconds 1000
            try { $samples.Add([double](Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop).PercentProcessorTime) }
            catch { $samples.Add([double](Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Measure-Object -Property LoadPercentage -Average).Average) }
        }
        $seconds = [math]::Max(0.5, $clock.Elapsed.TotalSeconds)
        $facts.CpuPercent = [math]::Round(($samples | Measure-Object -Average).Average, 1)
        $facts.TopCpu = @(Select-TopCpuPrograms -Before $before.Times -After (Get-ProcessCpuSnapshot).Times -Seconds $seconds -Cores ([math]::Max(1, [Environment]::ProcessorCount)) -Count 5)
    }
    catch { $facts.Errors['cpu'] = $_.Exception.Message }

    try { $facts.Startup = @(Get-StartupItems) } catch { $facts.Errors['startup'] = $_.Exception.Message }

    # power plan by GUID (the plan names are translated); laptop on mains power?
    try {
        $out = & "$env:SystemRoot\System32\powercfg.exe" /getactivescheme 2>&1
        if ([string]$out -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*\(([^)]*)\)') {
            $facts.PowerPlan = [pscustomobject]@{ Guid = $Matches[1].ToLower(); Name = $Matches[2] }
        }
        $battery = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)[0]
        if ($battery -and (Get-IsPortablePC)) {
            $facts.IsLaptop = $true
            $facts.OnAC = [int]$battery.BatteryStatus -notin 1, 4, 5        # 1, 4, 5 = running on battery
        }
    }
    catch { $facts.Errors['power'] = $_.Exception.Message }

    try {
        $facts.PagefileAuto = [bool](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).AutomaticManagedPagefile
        $facts.PagefileMB = [double](@(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction Stop) | Measure-Object -Property AllocatedBaseSize -Sum).Sum
    }
    catch { $facts.Errors['pagefile'] = $_.Exception.Message }

    try { $facts.Temp = Measure-TempSize } catch { $facts.Errors['temp'] = $_.Exception.Message }
    return $facts
}
