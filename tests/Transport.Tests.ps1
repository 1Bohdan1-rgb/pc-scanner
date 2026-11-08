. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The seam for remote scans: Start-Scan and Step-Scan talk only to a transport. A fake transport proves the engine
# needs nothing else. No real remote session exists yet.

# A transport that hands out prepared facts, as a remote one would.
function New-FakeTransport {
    param([string]$Source = 'Remote', [hashtable]$Facts, [string]$TargetHost = 'TARGET-PC', [string]$TargetIP = '10.0.0.9')
    $global:FakeScan = @{ Log = New-Object Collections.ArrayList; Facts = $Facts; Source = $Source; TargetHost = $TargetHost; TargetIP = $TargetIP }
    [pscustomobject]@{
        Source       = $Source
        ReportDir    = $null
        Log          = $global:FakeScan.Log
        Open         = { $f = $global:FakeScan; [void]$f.Log.Add('open'); New-ScanContext -Source $f.Source -TargetHost $f.TargetHost -TargetIP $f.TargetIP -OperatorHost 'OPERATOR-PC' -OperatorUser 'OPERATOR-PC\jane' -Elevated $true -Consent $(if ($f.Source -ne 'Local') { 'allowed' } else { '' }) }
        StartCheck   = { param($Files, $Command, $Parameters) [void]$global:FakeScan.Log.Add("start $Command"); [pscustomobject]@{ Name = $Command; Handle = [pscustomobject]@{ IsCompleted = $true }; State = @{ Started = Get-Date }; Submitted = Get-Date } }
        GetRunningMs = { param($Job) 1 }
        Receive      = { param($Job) [void]$global:FakeScan.Log.Add("receive $($Job.Name)"); $global:FakeScan.Facts[$Job.Name] }
        Stop         = { param($Job) [void]$global:FakeScan.Log.Add("stop $($Job.Name)") }
        Close        = { [void]$global:FakeScan.Log.Add('close') }
    }
}

# Real Start-Scan + Step-Scan on the real window (never shown), with the chosen checks.
function Invoke-TestScan {
    param($Transport, [string[]]$CheckIds = @('disk'))
    Set-ScanTransport -Transport $Transport
    $script:ScanTimer = New-Object Windows.Threading.DispatcherTimer
    $script:UI.PermissionCheck.IsChecked = $true
    $script:DemoMode = $true          # no header job
    Start-Scan
    $guard = 0
    while ($script:IsScanning -and $guard -lt 200) { Step-Scan; $guard++ }
}

Describe 'Transport: the contract' {
    It 'the local transport fulfils it' {
        { Assert-ScanTransport -Transport (New-LocalTransport) } | Should Not Throw
        (New-LocalTransport).Source | Should Be 'Local'
    }
    It 'something incomplete is refused, naming what is missing' {
        { Assert-ScanTransport -Transport ([pscustomobject]@{ Source = 'Local' }) } | Should Throw 'missing: ReportDir, Open'
        $bad = New-LocalTransport
        $bad.Open = 'not code'
        { Assert-ScanTransport -Transport $bad } | Should Throw 'must be a scriptblock'
        $bad = New-LocalTransport
        $bad.Source = 'Moon'
        { Assert-ScanTransport -Transport $bad } | Should Throw 'Unknown transport source'
    }
    It 'by default a scan is local' {
        $saved = $script:ScanTransport
        $script:ScanTransport = $null
        try { (Get-ScanTransport).Source | Should Be 'Local' } finally { $script:ScanTransport = $saved }
    }
    It 'the local transport only forwards to the background jobs' {
        $definition = (New-LocalTransport)
        $definition.StartCheck.ToString() | Should Match 'Start-BackgroundJob'
        $definition.GetRunningMs.ToString() | Should Match 'Get-BackgroundJobRunningMs'
        $definition.Receive.ToString() | Should Match 'Receive-BackgroundJob'
        $definition.Stop.ToString() | Should Match 'Stop-BackgroundJob'
    }
    It 'a real local job runs through it and gives its result' {
        $transport = New-LocalTransport
        $script:WorkerPool = [RunspaceFactory]::CreateRunspacePool(1, 1)
        $script:WorkerPool.Open()
        try {
            $file = Join-Path $TestDrive 'probe.ps1'
            Set-Content -LiteralPath $file -Value 'function Get-Probe { param($Value) [pscustomobject]@{ Echo = $Value } }'
            $job = & $transport.StartCheck @($file) 'Get-Probe' @{ Value = 42 }
            $wait = [Diagnostics.Stopwatch]::StartNew()
            while (-not $job.Handle.IsCompleted -and $wait.ElapsedMilliseconds -lt 30000) { Start-Sleep -Milliseconds 20 }
            (& $transport.Receive $job).Echo | Should Be 42
        }
        finally { $script:WorkerPool.Close() }
    }
    It 'the engine talks to the transport: Step-Scan calls no background job function itself' {
        $definition = (Get-Command Step-Scan).Definition
        $definition | Should Not Match 'Start-BackgroundJob|Receive-BackgroundJob|Stop-BackgroundJob|Get-BackgroundJobRunningMs'
        foreach ($member in 'StartCheck', 'GetRunningMs', 'Receive', 'Stop') { $definition | Should Match "\.$member" }
    }
}

Describe 'Transport: a full scan through it' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Transport = $script:ScanTransport; Demo = $script:DemoMode; Facts = $script:CheckFacts; Last = $script:LastScan }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    $script:CheckFacts = @{}
    Mock Get-ScanChecks { @($script:CheckRegistry | Where-Object Id -in 'disk', 'battery') }
    # the engine through a transport, in either edition: who may scan another PC is the remote module's (tests\remote)
    Mock Assert-OperatorAuthorized { $true }
    Mock Assert-TargetConsent { }

    It 'order: open, the checks, close; the results come from what the transport returned' {
        $transport = New-FakeTransport -Facts @{ 'Get-DiskFacts' = (New-DiskFacts -FreeGB 5 -SizeGB 100); 'Get-BatteryHealthFacts' = (New-BatteryFacts -NoBattery) }
        Invoke-TestScan -Transport $transport
        $transport.Log -join ',' | Should Be 'open,start Get-DiskFacts,receive Get-DiskFacts,start Get-BatteryHealthFacts,receive Get-BatteryHealthFacts,close'
        (Get-Card @($script:LastScan.Results) 'disk-space-C').Severity | Should Be 'Critical'
    }
    It 'a check that runs out of time is stopped through the transport, and shows as not checked' {
        $transport = New-FakeTransport -Facts @{}
        $transport.StartCheck = { param($Files, $Command, $Parameters) [pscustomobject]@{ Name = $Command; Handle = [pscustomobject]@{ IsCompleted = $false }; State = @{ Started = Get-Date }; Submitted = Get-Date } }
        $transport.GetRunningMs = { param($Job) 999999 }
        Invoke-TestScan -Transport $transport
        $transport.Log -contains 'stop Get-DiskFacts' | Should Be $true
        @($script:LastScan.Results)[0].Severity | Should Be 'Unknown'
    }
    It 'a transport that fails on one check gives a grey card, and the scan still finishes and closes' {
        $transport = New-FakeTransport -Facts @{}
        $transport.Receive = { param($Job) throw 'connection lost' }
        Invoke-TestScan -Transport $transport
        @($script:LastScan.Results)[0].Severity | Should Be 'Unknown'
        Get-ResultText @($script:LastScan.Results)[0] 'summary' | Should Match 'connection lost'
        $transport.Log -contains 'close' | Should Be $true
        $script:IsScanning | Should Be $false
    }

    $script:UI = $saved.UI; $script:ScanTransport = $saved.Transport; $script:DemoMode = $saved.Demo; $script:CheckFacts = $saved.Facts; $script:LastScan = $saved.Last
}

Describe 'ScanContext' {
    It 'local by default: this PC, no address, who started it, when' {
        $context = New-ScanContext
        $context.Source | Should Be 'Local'
        $context.TargetHost | Should Be $env:COMPUTERNAME
        $null -eq $context.TargetIP | Should Be $true
        $context.OperatorUser | Should Be ([Security.Principal.WindowsIdentity]::GetCurrent().Name)
        $context.OperatorHost | Should Be $env:COMPUTERNAME
        ((Get-Date) - $context.StartedAt).TotalMinutes -lt 1 | Should Be $true
    }
    It 'it carries every field the design asks for' {
        foreach ($field in 'Source', 'TargetHost', 'TargetIP', 'OperatorUser', 'OperatorHost', 'StartedAt') {
            @((New-ScanContext).PSObject.Properties.Name) -contains $field | Should Be $true
        }
    }
    It 'a remote scan needs a target and may have an address; a local one has no address' {
        { New-ScanContext -Source Remote } | Should Throw 'needs the name'
        (New-ScanContext -Source Remote -TargetHost 'PC-7' -TargetIP '10.0.0.7').TargetIP | Should Be '10.0.0.7'
        { New-ScanContext -Source Local -TargetIP '10.0.0.7' } | Should Throw 'no target address'
        { New-ScanContext -Source Moon } | Should Throw
    }
    It 'the local transport gives a local context' {
        $context = & (New-LocalTransport).Open
        $context.Source | Should Be 'Local'
        $context.TargetHost | Should Be $env:COMPUTERNAME
    }
    It 'it survives the serializer, so a transport can carry it' {
        $copy = [Management.Automation.PSSerializer]::Deserialize([Management.Automation.PSSerializer]::Serialize((New-ScanContext), 8))
        $copy.Source | Should Be 'Local'
        $null -eq $copy.TargetIP | Should Be $true
    }
    It 'nothing active before the first scan' {
        $savedLast = $script:LastScan; $savedScanning = $script:IsScanning
        $script:LastScan = $null; $script:IsScanning = $false
        try { $null -eq (Get-ActiveScanContext) | Should Be $true } finally { $script:LastScan = $savedLast; $script:IsScanning = $savedScanning }
    }
}

Describe 'Report and ticket take their names from the ScanContext' {
    $savedLast = $script:LastScan; $savedInfo = $script:SystemInfo
    $script:SystemInfo = [pscustomobject]@{
        Windows = $null; WindowsError = $null; Network = $null; Battery = $null; BatteryError = $null; disks = @(); diskError = $null; ComputerError = $null
        Computer = [pscustomobject]@{ Name = 'LOCAL-PC'; User = 'LOCAL-PC\localuser'; Manufacturer = 'Maker'; Model = 'Model'; Domain = $null; Workgroup = 'WORKGROUP'; EntraJoined = $false; EntraRegistered = $false; Tenant = $null }
    }
    $result = New-ScanResult -Id 'disk-1' -CheckId disk -Severity OK -TextKey diskSpaceOK -TextArgs @{ drive = 'C:'; free = 1.0; size = 2.0; freePct = 50.0 }
    $script:LastScan = [pscustomobject]@{
        Context = New-ScanContext -Source Remote -TargetHost 'TARGET-PC' -TargetIP '10.0.0.9' -OperatorHost 'OPERATOR-PC' -OperatorUser 'OPERATOR-PC\jane' -Elevated $true
        Mode = 'Quick'; Started = $script:FixedNow; Finished = $script:FixedNow; Results = @($result); Profile = 'work'
    }
    It 'the ticket names the target and the operator, not this PC' {
        $text = Get-TicketSummary
        $text | Should Match 'TARGET-PC'
        $text | Should Match 'jane'
        $text | Should Not Match 'LOCAL-PC|localuser'
    }
    It 'the report does too, and takes the rights from the scan' {
        $html = New-HtmlReport -Language 'en'
        $html | Should Match 'TARGET-PC'
        $html | Should Not Match 'LOCAL-PC'
        $html | Should Match ([regex]::Escape((Get-Text -Key 'report.admin')))
        $html | Should Not Match ([regex]::Escape((Get-Text -Key 'report.notAdmin')))
    }
    It 'Hide names replaces them' {
        $html = New-HtmlReport -Language 'en' -HideNames
        $html | Should Not Match 'TARGET-PC|jane'
        $html | Should Match 'PC-1'
    }
    It 'the file name uses the target' {
        $script:Paths.Reports = $TestDrive
        $saved = @(Save-HtmlReport -NoOpen)
        Split-Path -Leaf $saved[0] | Should Match '^PCScanner_TARGET-PC_'
    }
    It 'if the computer could not be read, the target is still named' {
        $info = Get-ContextInfo -Info ([pscustomobject]@{ Computer = $null; ComputerError = 'x' })
        (Get-ComputerHeaderText -Info $info).Title | Should Be 'TARGET-PC'
    }
    It 'before any scan the system info is used as it is' {
        $script:LastScan = $null
        (Get-ContextInfo -Info $script:SystemInfo).Computer.Name | Should Be 'LOCAL-PC'
    }
    $script:LastScan = $savedLast; $script:SystemInfo = $savedInfo
}

Describe 'User context: the person at the PC, not the account of the scan' {
    . (Join-Path $script:RepoRoot 'src\checks\Performance.Collect.ps1')
    . (Join-Path $script:RepoRoot 'src\checks\Audio.Collect.ps1')
    . (Join-Path $script:RepoRoot 'src\checks\Battery.Collect.ps1')
    . (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
    $other = [pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-1001'; Source = 'explorer'; IsProcessUser = $false; Hive = 'Registry::HKEY_USERS\S-1-5-21-1-2-3-1001' }
    $same = [pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-1000'; Source = 'process'; IsProcessUser = $true; Hive = 'HKCU:' }

    It 'a path of the current user becomes a path in their hive; others stay' {
        Resolve-UserRegistryPath -Path 'HKCU:\Software\X' -User $other | Should Be 'Registry::HKEY_USERS\S-1-5-21-1-2-3-1001\Software\X'
        Resolve-UserRegistryPath -Path 'HKCU:\Software\X' -User $same | Should Be 'HKCU:\Software\X'
        Resolve-UserRegistryPath -Path 'HKLM:\Software\X' -User $other | Should Be 'HKLM:\Software\X'
    }
    It 'Store app settings live in a separate hive for another account' {
        Get-UserClassesPath -User $other | Should Be 'Registry::HKEY_USERS\S-1-5-21-1-2-3-1001_Classes'
        Get-UserClassesPath -User $same | Should Be 'HKCU:\Software\Classes'
    }
    It 'startup: every per-user read goes to their hive and their folder' {
        $global:SeenPaths = New-Object Collections.ArrayList
        Mock Get-ItemProperty { [void]$global:SeenPaths.Add([string]$Path); throw 'no key' }
        Mock Get-UserShellFolder { [void]$global:SeenPaths.Add("shell:$Name"); $null }
        Mock Get-StoreStartupItems { [void]$global:SeenPaths.Add("store:$($User.Sid)") }
        @(Get-StartupItems -User $other).Count | Should Be 0
        @($global:SeenPaths | Where-Object { $_ -like 'HKCU:*' }).Count | Should Be 0
        @($global:SeenPaths | Where-Object { $_ -like 'Registry::HKEY_USERS\S-1-5-21-1-2-3-1001\*Run' }).Count | Should BeGreaterThan 0
        $global:SeenPaths -contains 'shell:Startup' | Should Be $true
        $global:SeenPaths -contains 'store:S-1-5-21-1-2-3-1001' | Should Be $true
    }
    It 'temp size: their temp folder' {
        $local = Join-Path $TestDrive 'Local'
        New-Item -ItemType Directory -Path (Join-Path $local 'Temp') -Force | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $local 'Temp\file.bin'), (New-Object byte[] 123456))
        Mock Get-UserShellFolder { Join-Path $TestDrive 'Local' }
        (Measure-TempSize -User $other).Bytes -ge 123456 | Should Be $true
    }
    It 'audio privacy: their hive, and the machine setting stays the machine''s' {
        $global:SeenPaths = New-Object Collections.ArrayList
        Mock Get-ItemProperty { [void]$global:SeenPaths.Add([string]$Path); [pscustomobject]@{ Value = 'Allow' } }
        (Get-CapabilityConsent -Capability webcam -User $other).Apps | Should Be 'Allow'
        @($global:SeenPaths | Where-Object { $_ -like 'HKCU:*' }).Count | Should Be 0
        @($global:SeenPaths | Where-Object { $_ -like 'Registry::HKEY_USERS\S-1-5-21-1-2-3-1001\*ConsentStore\webcam' }).Count | Should Be 1
        @($global:SeenPaths | Where-Object { $_ -like 'Registry::HKEY_USERS\S-1-5-21-1-2-3-1001\*NonPackaged' }).Count | Should Be 1
        @($global:SeenPaths | Where-Object { $_ -like 'HKLM:*ConsentStore\webcam' }).Count | Should Be 1
    }
    It 'the startup switch acts where the list reads: their hive' {
        $global:WrittenTo = $null
        Mock Get-ItemProperty { [pscustomobject]@{ Steam = 'x' } }
        Mock Test-Path { $true }
        Mock New-ItemProperty { $global:WrittenTo = $Path }
        Set-StartupItemState -Location 'HKCU-Run' -Name 'Steam' -Enabled $false -User $other | Should Match 'Disabled'
        $global:WrittenTo | Should Match '^Registry::HKEY_USERS\\S-1-5-21-1-2-3-1001\\.*StartupApproved\\Run$'
    }
    It 'the battery check gets its folder from the transport, and works with none' {
        (New-LocalTransport).ReportDir | Should Be $script:Paths.Reports
        $check = @($script:CheckRegistry | Where-Object Id -eq 'battery')[0]
        (Get-BackgroundParameters -Background $check.Background).ReportDir | Should Be (Get-ScanTransport).ReportDir
        (Get-Command Get-PowercfgBattery).Parameters['ReportDir'].Attributes.Mandatory -contains $true | Should Be $false
    }
    It 'no collector reads the current user directly any more, apart from the table of where startup items live' {
        foreach ($file in Get-ChildItem (Join-Path $script:RepoRoot 'src\checks') -Filter '*.Collect.ps1') {
            $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            $bad = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.StringConstantExpressionAst] -or $n -is [Management.Automation.Language.ExpandableStringExpressionAst] }, $true) | Where-Object {
                $_.Value -match '^HKCU:' -and $_.Value -notmatch 'CurrentVersion\\(Run$|Explorer\\StartupApproved)' -and -not ($_.Parent -is [Management.Automation.Language.CommandParameterAst])
            } | Where-Object { $_.Extent.Text -notmatch 'CapabilityAccessManager|\$base' }
            @($bad | ForEach-Object { "$($file.Name):$($_.Extent.StartLineNumber)" }) -join ', ' | Should Be ''
        }
    }
    It 'a collector needs no fix code: no check loads Fix.Run.ps1' {
        foreach ($check in @($script:CheckRegistry)) { @($check.Background.Files) -contains $script:Paths.FixRunner | Should Be $false }
    }
    It 'a collector or an engine file uses no variable and no function that only Fix.Run.ps1 has' {
        $parse = { param($Path) [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null) }
        $fix = & $parse (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
        $variables = @{}
        foreach ($statement in $fix.EndBlock.Statements) { if ($statement -is [Management.Automation.Language.AssignmentStatementAst]) { $variables[$statement.Left.Extent.Text.TrimStart('$')] = $true } }
        $functions = @{}
        foreach ($function in $fix.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) { $functions[$function.Name] = $true }
        $files = @(Get-ChildItem (Join-Path $script:RepoRoot 'src') -Recurse -Filter '*.Collect.ps1') + @(Get-ChildItem (Join-Path $script:RepoRoot 'src\engine') -Filter '*.ps1')
        $found = foreach ($file in $files) {
            $ast = & $parse $file.FullName
            $own = @{}
            foreach ($assignment in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] }, $true)) { $own[$assignment.Left.Extent.Text.TrimStart('$')] = $true }
            foreach ($variable in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.VariableExpressionAst] }, $true)) {
                $name = $variable.VariablePath.UserPath -replace '^script:', ''
                if ($variables[$name] -and -not $own[$name]) { "$($file.Name):$($variable.Extent.StartLineNumber) `$$name" }
            }
            foreach ($call in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
                $name = $call.GetCommandName()
                if ($name -and $functions[$name]) { "$($file.Name):$($call.Extent.StartLineNumber) $name" }
            }
        }
        @($found) -join ', ' | Should Be ''
    }
    It 'the moved helpers are read-only' {
        foreach ($name in 'SignedInUser.ps1', 'Reads.ps1') {
            $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot "src\engine\$name"), [ref]$null, [ref]$null)
            $calls = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
            @($calls | Where-Object { $_ -match '^(Set-|Remove-|New-Item|Stop-|Start-Process|Clear-|Rename-|Move-|Disable-|Enable-)' }) -join ', ' | Should Be ''
        }
    }
}

Describe 'User context: on this PC, where the two are the same person' {
    . (Join-Path $script:RepoRoot 'src\checks\Performance.Collect.ps1')
    . (Join-Path $script:RepoRoot 'src\checks\Audio.Collect.ps1')
    $me = Get-SignedInUser
    $hkcu = [pscustomobject]@{ Sid = $me.Sid; Source = 'process'; IsProcessUser = $true; Hive = 'HKCU:' }
    It 'the Startup folder is the one Windows reports' {
        Get-StartupFolderPath -Folder 'Startup' -User $me | Should Be ([Environment]::GetFolderPath('Startup'))
    }
    It 'the startup list through their hive is the same as through HKCU' {
        $print = { param($Items) @($Items | ForEach-Object { "$($_.Location)|$($_.Name)|$($_.Enabled)|$($_.Kind)|$($_.Company)" }) -join "`n" }
        & $print @(Get-StartupItems -User $me) | Should BeExactly (& $print @(Get-StartupItems -User $hkcu))
    }
    It 'the audio privacy switches through their hive are the same as through HKCU' {
        foreach ($capability in 'webcam', 'microphone') {
            $a = Get-CapabilityConsent -Capability $capability -User $me
            $b = Get-CapabilityConsent -Capability $capability -User $hkcu
            "$($a.Apps)|$($a.DesktopApps)" | Should BeExactly "$($b.Apps)|$($b.DesktopApps)"
        }
    }
}

Describe 'Fix gate: fixes only on a local scan' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Transport = $script:ScanTransport; Demo = $script:DemoMode; Facts = $script:CheckFacts; Last = $script:LastScan; Remote = $script:RemoteCheckFacts }
    $remote = New-ScanContext -Source Remote -TargetHost 'TARGET-PC' -OperatorHost 'O' -OperatorUser 'O\u' -Elevated $true
    $local = New-ScanContext -Elevated $true
    Mock Write-ActionLog { $global:GateLog = $Result }
    Mock Assert-OperatorAuthorized { $true }      # in either edition: the gate is what is tested here
    Mock Assert-TargetConsent { }

    It 'the rule: allowed before a scan and on a local one, blocked on a remote one' {
        Test-FixesAllowed -Context $null | Should Be $true
        Test-FixesAllowed -Context $local | Should Be $true
        Test-FixesAllowed -Context $remote | Should Be $false
    }
    It 'unknown source: blocked, so a mistake can never open the gate' {
        Test-FixesAllowed -Context ([pscustomobject]@{ Source = 'Agent' }) | Should Be $false
    }
    It 'by default it asks the scan on screen' {
        $script:IsScanning = $false
        $script:LastScan = [pscustomobject]@{ Context = $remote; Results = @() }
        Test-FixesAllowed | Should Be $false
        $script:LastScan = [pscustomobject]@{ Context = $local; Results = @() }
        Test-FixesAllowed | Should Be $true
    }
    Context 'on a remote scan' {
        $fix = $script:FixRegistry['flushDns']
        It 'no fix is available in Quick tools' {
            $script:LastScan = [pscustomobject]@{ Context = $remote; Results = @() }
            Test-FixAvailable -Fix $fix | Should Be $false
        }
        It 'a card offers none, even if it says it is local' {
            $script:LastScan = [pscustomobject]@{ Context = $remote; Results = @() }
            $result = New-ScanResult -Id 'net' -CheckId network -Severity Warning -TextKey netDnsBroken -Source Live
            @(Get-OfferedFixes -Result $result).Count | Should Be 0
        }
        It 'a fix asked for directly is refused and logged' {
            $script:LastScan = [pscustomobject]@{ Context = $remote; Results = @() }
            $script:FixInProgress = $false; $script:IsScanning = $false; $global:GateLog = $null
            Invoke-Fix -FixId 'flushDns'
            $global:GateLog | Should Match 'rejected: remote'
            $script:FixInProgress | Should Be $false
        }
        It '"Fix all safe issues" is refused' {
            $script:LastScan = [pscustomobject]@{ Context = $remote; Results = @() }
            $script:FixInProgress = $false; $script:IsScanning = $false; $global:GateLog = $null
            Invoke-FixAll
            $global:GateLog | Should Match 'rejected: remote'
        }
    }
    Context 'on a local scan nothing changes' {
        It 'fixes stay available and offered' {
            $script:LastScan = [pscustomobject]@{ Context = $local; Results = @() }
            Test-FixAvailable -Fix $script:FixRegistry['flushDns'] | Should Be $true
            $result = New-ScanResult -Id 'net' -CheckId network -Severity Warning -TextKey netDnsBroken -Source Live
            @(Get-OfferedFixes -Result $result | ForEach-Object Id) -contains 'flushDns' | Should Be $true
        }
    }
    Context 'a whole remote scan through a fake transport' {
        $script:UI = Import-Xaml -Path $script:Paths.MainXaml
        $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
        Mock Get-ScanChecks { @($script:CheckRegistry | Where-Object Id -in 'disk', 'battery') }
        Mock Update-FixBanner { }
        $localDisk = New-DiskFacts -FreeGB 400 -SizeGB 500
        $script:CheckFacts = @{ disk = $localDisk }
        $script:SystemInfo = $null
        [void](Get-SystemInfo)          # the real one, nothing read yet: disks and network are empty
        $transport = New-FakeTransport -Facts @{ 'Get-DiskFacts' = (New-DiskFacts -FreeGB 5 -SizeGB 100); 'Get-BatteryHealthFacts' = (New-BatteryFacts -NoBattery) }
        Invoke-TestScan -Transport $transport

        It 'the results are marked Remote' {
            @($script:LastScan.Results | Where-Object { $_.Source -ne 'Remote' }).Count | Should Be 0
            $script:LastScan.Context.Source | Should Be 'Remote'
            $script:LastScan.Context.TargetHost | Should Be 'TARGET-PC'
        }
        It 'a target''s facts never reach what the local fixes read' {
            $script:CheckFacts['disk'] | Should Be $localDisk
            $script:CheckFacts.ContainsKey('battery') | Should Be $false
            $script:RemoteCheckFacts['disk'].Volumes[0].freeGB | Should Be 5
        }
        It 'the header of this PC is left alone' {
            $null -eq $script:SystemInfo.disks | Should Be $true
            $null -eq $script:SystemInfo.Network | Should Be $true
        }
        It 'its cards have no fix, space or details button, and say where they come from' {
            $card = New-ResultCard -Result (Get-Card @($script:LastScan.Results) 'disk-space-C')
            @($card.FindName('FixButtons').Children | Where-Object { -not ($_.Tag -is [hashtable] -and $_.Tag.DiskUsageDrive) }).Count | Should Be 0      # only the read-only "What's taking up disk space" panel (sizes, no actions) may be there
            Get-Text -Key 'badge.remote' | Should Not Be 'badge.remote'
            Get-Text -Key 'badge.remoteTip' | Should Not Be 'badge.remoteTip'
        }
        It 'a local scan afterwards is local again, and its facts are stored' {
            $script:ScanTransport = New-FakeTransport -Source 'Local' -TargetHost $env:COMPUTERNAME -TargetIP '' -Facts @{ 'Get-DiskFacts' = (New-DiskFacts -FreeGB 300 -SizeGB 500); 'Get-BatteryHealthFacts' = (New-BatteryFacts -NoBattery) }
            Invoke-TestScan -Transport $script:ScanTransport
            $script:LastScan.Context.Source | Should Be 'Local'
            @($script:LastScan.Results | Where-Object { $_.Source -ne 'Live' }).Count | Should Be 0
            $script:CheckFacts['disk'].Volumes[0].freeGB | Should Be 300
            Test-FixesAllowed | Should Be $true
        }
    }
    $script:UI = $saved.UI; $script:ScanTransport = $saved.Transport; $script:DemoMode = $saved.Demo; $script:CheckFacts = $saved.Facts; $script:LastScan = $saved.Last; $script:RemoteCheckFacts = $saved.Remote
    $script:IsScanning = $false; $script:SystemInfo = $null
}

Describe 'Sources: Agent is reserved, and the paths of today did not change' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Transport = $script:ScanTransport; Demo = $script:DemoMode; Facts = $script:CheckFacts; Last = $script:LastScan; Remote = $script:RemoteCheckFacts }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    $script:CheckFacts = @{ disk = 'this PC' }
    Mock Get-ScanChecks { @($script:CheckRegistry | Where-Object Id -in 'disk', 'battery') }
    Mock Assert-OperatorAuthorized { $true }
    Mock Assert-TargetConsent { }      # in either edition (the public one refuses without the remote module)
    $facts = @{ 'Get-DiskFacts' = (New-DiskFacts -FreeGB 5 -SizeGB 100); 'Get-BatteryHealthFacts' = (New-BatteryFacts -NoBattery) }

    It 'the value is known in all three places, and an unknown one is still refused' {
        (New-ScanContext -Source Agent -TargetHost 'PC-1' -Elevated $true).Source | Should Be 'Agent'
        (New-ScanResult -CheckId disk -Severity OK -TextKey diskSpaceOK -Source Agent).Source | Should Be 'Agent'
        { Assert-ScanTransport -Transport (New-FakeTransport -Source Agent -Facts @{}) } | Should Not Throw
        { New-ScanContext -Source Moon -TargetHost 'PC-1' -Elevated $true } | Should Throw
    }
    It 'like a remote scan, it needs a target' {
        { New-ScanContext -Source Agent -Elevated $true } | Should Throw 'needs the name'
    }
    It 'every real check goes through the transport: none reads this PC on the side' {
        @($script:CheckRegistry | Where-Object { -not $_.Background }).Count | Should Be 0
    }
    It 'the header decisions ask what they mean, not the fix gate' {
        foreach ($name in 'Disk', 'Network') {
            $text = Get-Content (Join-Path $script:RepoRoot "src\checks\$name.ps1") -Raw
            $text | Should Match 'Test-ScanIsThisPc'
            $text | Should Not Match 'Test-FixesAllowed'
        }
    }
    It 'each source and the gate today: only Local has fixes' {
        foreach ($case in @(@{ S = 'Local'; Fixes = $true }, @{ S = 'Remote'; Fixes = $false }, @{ S = 'Agent'; Fixes = $false })) {
            $context = New-ScanContext -Source $case.S -TargetHost 'PC-1' -Elevated $true
            Test-FixesAllowed -Context $context | Should Be $case.Fixes
            Test-ScanIsThisPc -Context $context | Should Be $case.Fixes
        }
        Test-FixesAllowed -Context $null | Should Be $true
    }
    Context 'a scan through each' {
        It 'Local: Live results, no authorization, facts for the local fixes' {
            Invoke-TestScan -Transport (New-FakeTransport -Source Local -TargetHost $env:COMPUTERNAME -TargetIP '' -Facts $facts)
            @($script:LastScan.Results | Where-Object { $_.Source -ne 'Live' }).Count | Should Be 0
            Assert-MockCalled Assert-OperatorAuthorized -Times 0 -Exactly -Scope It
            $null -ne $script:CheckFacts['disk'] | Should Be $true
            Test-FixesAllowed | Should Be $true
        }
        It 'Remote: Remote results, authorized, no fixes' {
            $script:CheckFacts = @{ disk = 'this PC' }
            Invoke-TestScan -Transport (New-FakeTransport -Source Remote -Facts $facts)
            @($script:LastScan.Results | Where-Object { $_.Source -ne 'Remote' }).Count | Should Be 0
            Assert-MockCalled Assert-OperatorAuthorized -Times 1 -Exactly -Scope It
            $script:CheckFacts['disk'] | Should Be 'this PC'
            Test-FixesAllowed | Should Be $false
        }
        It 'Agent: marked as such, not as this PC; authorized; no fixes and no local facts; then local again' {
            Invoke-TestScan -Transport (New-FakeTransport -Source Agent -Facts $facts)
            $results = @($script:LastScan.Results)
            @($results | Where-Object { $_.Source -ne 'Agent' }).Count | Should Be 0
            Assert-MockCalled Assert-OperatorAuthorized -Times 1 -Exactly -Scope It
            $script:CheckFacts['disk'] | Should Be 'this PC'
            $null -ne $script:RemoteCheckFacts['disk'] | Should Be $true
            Test-FixesAllowed | Should Be $false
            foreach ($result in $results) {
                @(Get-OfferedFixes -Result $result).Count | Should Be 0
                @((New-ResultCard -Result $result).FindName('FixButtons').Children | Where-Object { -not ($_.Tag -is [hashtable] -and $_.Tag.DiskUsageDrive) }).Count | Should Be 0      # only the read-only "What's taking up disk space" panel (sizes, no actions) may be there
            }
            (Get-ScanTransport).Source | Should Be 'Local'
        }
        It 'a local transport that hands out another PC''s context cannot skip the check' {
            $transport = New-FakeTransport -Source Remote -Facts $facts
            $transport.Source = 'Local'
            Invoke-TestScan -Transport $transport
            Assert-MockCalled Assert-OperatorAuthorized -Times 1 -Exactly -Scope It
        }
    }
    It 'the badge has its text in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try { foreach ($key in 'badge.agent', 'badge.agentTip') { Get-Text -Key $key | Should Not Be $key } }
            finally { Set-Language -Code 'en' }
        }
    }
    $script:UI = $saved.UI; $script:ScanTransport = $saved.Transport; $script:DemoMode = $saved.Demo; $script:CheckFacts = $saved.Facts; $script:LastScan = $saved.Last; $script:RemoteCheckFacts = $saved.Remote
    $script:IsScanning = $false
}
