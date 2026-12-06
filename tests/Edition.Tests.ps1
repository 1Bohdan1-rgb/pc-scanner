. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The public edition: no src\remote. src\transport\RemoteHooks.ps1 stands in for the remote module, and every
# stand-in fails closed. In the full edition the module redefines them, so these tests load the stand-ins themselves:
# dot-sourced inside an It, they are found first (PowerShell looks functions up through the callers' scopes).

$script:HooksFile = Join-Path $script:RepoRoot 'src\transport\RemoteHooks.ps1'

Describe 'Edition: the stand-ins for the remote module refuse' {
    $context = New-ScanContext -Source Remote -TargetHost 'PC-2' -Elevated $true -Consent 'allowed'

    It 'operator authorization and the target''s consent: refused, even with consent given' {
        . $script:HooksFile
        { Assert-OperatorAuthorized -Context $context } | Should Throw '@scan.otherPcUnavailable'
        { Assert-TargetConsent -Context $context } | Should Throw '@scan.otherPcUnavailable'
    }
    It 'no fix goes to another PC' {
        . $script:HooksFile
        $agent = New-ScanContext -Source Agent -TargetHost 'PC-2' -Elevated $true
        $agent | Add-Member -NotePropertyName AgentSessionId -NotePropertyValue 7
        Test-AgentFixContext -Context $agent | Should Be $false
        # a real DNS failure card for which this PC's own scan DOES offer a fix ("Flush DNS cache"): the stand-in
        # must still offer nothing for another PC (a made-up key would pass without proving it)
        $dnsCard = New-ScanResult -CheckId network -Severity Critical -TextKey netDnsBroken -Source Agent
        Get-ResultText $dnsCard 'title' | Should Match 'DNS'      # a key with a text (a made-up one has none)
        $script:FixRegistry['flushDns'].OfferedFor -contains $dnsCard.TextKey | Should Be $true
        @(Get-AgentOfferedFixes -Result $dnsCard).Count | Should Be 0
        { Invoke-AgentFix -FixId 'flushDns' } | Should Throw 'no remote module'
        { Start-AgentFixRun -Context @{ Fix = @{ Id = 'flushDns' } } } | Should Throw 'no remote module'
    }
    It 'another PC''s overview is "not read", never this PC''s values' {
        . $script:HooksFile
        $info = Get-TargetSystemInfo
        $info.Computer | Should BeNullOrEmpty
        $info.ComputerError | Should Be 'not read'
        @($info.disks).Count | Should Be 0
    }
    It 'the rest does nothing, and the module adds no settings' {
        . $script:HooksFile
        { Complete-RemoteScan -State @{ Context = $context } -Results @(); Stop-RemoteWork; Initialize-RemoteModule -Settings @{ extra = @{} } } | Should Not Throw
        @((Get-RemoteSettings).Keys).Count | Should Be 0
    }
    It 'the refusal has its text in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            Get-Text -Key 'scan.otherPcUnavailable' | Should Not Be 'scan.otherPcUnavailable'
        }
        Set-Language -Code 'en'
    }
}

Describe 'Edition: without the module, a scan of another PC never starts' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Transport = $script:ScanTransport; Demo = $script:DemoMode; Last = $script:LastScan }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8

    It 'Start-Scan refuses it, nothing is read there, and the next scan is of this PC' {
        . $script:HooksFile
        $global:EditionLog = New-Object Collections.ArrayList
        $transport = [pscustomobject]@{
            Source = 'Remote'; ReportDir = $null
            Open = { [void]$global:EditionLog.Add('open'); New-ScanContext -Source Remote -TargetHost 'PC-2' -Elevated $true -Consent 'allowed' }
            StartCheck = { param($Files, $Command, $Parameters) [void]$global:EditionLog.Add("start $Command") }
            GetRunningMs = { param($Job) 1 }; Receive = { param($Job) }; Stop = { param($Job) }
            Close = { [void]$global:EditionLog.Add('close') }
        }
        Set-ScanTransport -Transport $transport
        $script:UI.PermissionCheck.IsChecked = $true
        $script:DemoMode = $true
        { Start-Scan } | Should Throw '@scan.otherPcUnavailable'
        [bool]$script:IsScanning | Should Be $false
        @($global:EditionLog | Where-Object { $_ -like 'start *' }).Count | Should Be 0
        $global:EditionLog -contains 'close' | Should Be $true
        (Get-ScanTransport).Source | Should Be 'Local'
    }

    $script:UI = $saved.UI; $script:ScanTransport = $saved.Transport; $script:DemoMode = $saved.Demo; $script:LastScan = $saved.Last
}

Describe 'Edition: the scan panel''s extra buttons' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Scanning = $script:IsScanning; Fixing = $script:FixInProgress }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Update-UiStrings

    It 'the window itself has none: no button for another PC is written in it' {
        $script:UI.ExtraActionsPanel.Children.Count | Should Be 0
        $xaml = Get-Content -LiteralPath $script:Paths.MainXaml -Raw
        $xaml | Should Not Match 'RemoteScanButton|OperatorButton|remote\.button|operator\.button'
    }
    It 'without the module, starting up adds none' {
        & { . $script:HooksFile; Initialize-RemoteModule -Settings @{ extra = @{} } }
        $script:UI.ExtraActionsPanel.Children.Count | Should Be 0
    }
    It 'a module''s button: in the panel, found by name, with its text, and it works' {
        $global:PanelClicks = 0
        $button = Add-ScanPanelButton -Name 'TestExtraButton' -Glyph 0xE721 -TextKey 'scan.title' -OnClick { $global:PanelClicks++ }
        $script:UI.TestExtraButton | Should Be $button
        $script:UI.ExtraActionsPanel.Children.Contains($button) | Should Be $true
        $button.Content.Children[1].Text | Should Be (Get-Text -Key 'scan.title')
        $button.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
        $global:PanelClicks | Should Be 1
    }
    It 'it is off while a scan or a fix runs' {
        $script:FixInProgress = $false
        $script:IsScanning = $true; Update-ScanButton
        $script:UI.TestExtraButton.IsEnabled | Should Be $false
        $script:IsScanning = $false; Update-ScanButton
        $script:UI.TestExtraButton.IsEnabled | Should Be $true
        $script:FixInProgress = $true; Update-ScanButton
        $script:UI.TestExtraButton.IsEnabled | Should Be $false
    }

    $script:UI = $saved.UI; $script:IsScanning = $saved.Scanning; $script:FixInProgress = $saved.Fixing
}

Describe 'Edition: settings.json keeps what this edition does not know' {
    $savedExtra = $script:SettingsExtra

    It 'a value written by the full edition survives a save in the public one' {
        [IO.File]::WriteAllText($script:Paths.Settings, '{ "language": "uk", "profile": "home", "server": "10.0.0.5:8000", "future": "x" }')
        $settings = Get-Settings
        $settings.language | Should Be 'uk'
        $settings.profile | Should Be 'home'
        $settings.extra['server'] | Should Be '10.0.0.5:8000'
        $script:SettingsExtra = $settings.extra
        $script:Language = 'en'; $script:Profile = 'work'
        & { . $script:HooksFile; Save-Settings }
        $saved = Get-Content -LiteralPath $script:Paths.Settings -Raw | ConvertFrom-Json
        $saved.language | Should Be 'en'
        $saved.server | Should Be '10.0.0.5:8000'
        $saved.future | Should Be 'x'
    }
    It 'an unknown value can never replace language or profile' {
        $script:SettingsExtra = [ordered]@{ language = 'xx'; profile = 'evil' }
        $script:Language = 'en'; $script:Profile = 'work'
        & { . $script:HooksFile; Save-Settings }
        $saved = Get-Content -LiteralPath $script:Paths.Settings -Raw | ConvertFrom-Json
        $saved.language | Should Be 'en'
        $saved.profile | Should Be 'work'
    }

    $script:SettingsExtra = $savedExtra
    Remove-Item -LiteralPath $script:Paths.Settings -ErrorAction SilentlyContinue
}

# The line between the two: what is outside src\remote (and tests\remote) must stand on its own. These run in both
# editions; the ones that need the module's names are skipped where it is not there.
Describe 'Edition: the line between the public app and the remote module' {
    $remoteDir = Join-Path $script:RepoRoot 'src\remote'
    $hasRemote = Test-Path -LiteralPath $remoteDir -PathType Container
    $privateSections = @('consent', 'operator', 'agent', 'invite', 'session', 'remote')
    $publicCode = @(Get-ChildItem (Join-Path $script:RepoRoot 'src') -Recurse -Include *.ps1, *.xaml | Where-Object { -not $_.FullName.StartsWith($remoteDir + '\') })
    $publicTests = @(Get-ChildItem (Join-Path $script:RepoRoot 'tests') -Filter '*.ps1')        # not tests\remote
    function Get-Calls {
        param([IO.FileInfo]$File)
        $ast = [Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$null, [ref]$null)
        $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ }
    }
    # what only the module defines: its functions, less the stand-ins the public app has for them
    $standIns = @([Management.Automation.Language.Parser]::ParseFile($script:HooksFile, [ref]$null, [ref]$null).FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object Name)
    $moduleOnly = @(if ($hasRemote) {
            foreach ($file in Get-ChildItem $remoteDir -Recurse -Filter '*.ps1') {
                [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null).FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object Name
            }
        }) | Where-Object { $standIns -notcontains $_ } | Select-Object -Unique

    It 'the edition is decided by the src\remote folder being there, not by a setting or a switch' {
        $script:Edition | Should Be $(if ($hasRemote) { 'Full' } else { 'Public' })
        $source = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\PCScanner.ps1') -Raw
        $source | Should Match ([regex]::Escape("`$script:Edition = if (Test-Path -LiteralPath `$script:Paths.RemoteDir -PathType Container) { 'Full' } else { 'Public' }"))
        $source | Should Not Match '\[switch\]\$Edition|\$settings\.edition'
    }
    It 'the full edition has loaded the module, and the public one has only the stand-ins' {
        if ($hasRemote) {
            (Get-Command Assert-TargetConsent).ScriptBlock.File | Should Be (Join-Path $remoteDir 'Authorization.ps1')
            Test-Path -LiteralPath (Join-Path $remoteDir 'Remote.ps1') | Should Be $true
        }
        else {
            (Get-Command Assert-TargetConsent).ScriptBlock.File | Should Be $script:HooksFile
        }
    }
    It 'no public file calls the module, except through the stand-ins' {
        if (-not $hasRemote) { Set-TestInconclusive -Message 'no src\remote in this edition: nothing to call'; return }
        $moduleOnly.Count | Should BeGreaterThan 20
        $found = foreach ($file in $publicCode | Where-Object Extension -eq '.ps1') {
            foreach ($name in @(Get-Calls -File $file | Where-Object { $moduleOnly -contains $_ } | Select-Object -Unique)) { "$($file.Name): $name" }
        }
        @($found) -join ', ' | Should Be ''
    }
    It 'no public test calls the module either (those are in tests\remote)' {
        if (-not $hasRemote) { Set-TestInconclusive -Message 'no src\remote in this edition'; return }
        $found = foreach ($file in $publicTests) {
            foreach ($name in @(Get-Calls -File $file | Where-Object { $moduleOnly -contains $_ } | Select-Object -Unique)) { "$($file.Name): $name" }
        }
        @($found) -join ', ' | Should Be ''
    }
    It 'the app''s own texts have none of the module''s sections' {
        foreach ($code in 'en', 'uk') {
            $json = Get-Content -LiteralPath (Join-Path $script:RepoRoot "src\lang\$code.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            @($json.PSObject.Properties.Name | Where-Object { $privateSections -contains $_ }) -join ', ' | Should Be ''
        }
    }
    It 'no public file asks for a text that only the module has' {
        if (-not $hasRemote) { Set-TestInconclusive -Message 'no src\remote in this edition'; return }
        $public = @{}; $module = @{}
        ConvertTo-FlatTable -Node (Get-Content (Join-Path $script:RepoRoot 'src\lang\en.json') -Raw -Encoding UTF8 | ConvertFrom-Json) -Prefix '' -Table $public
        ConvertTo-FlatTable -Node (Get-Content (Join-Path $remoteDir 'lang\en.json') -Raw -Encoding UTF8 | ConvertFrom-Json) -Prefix '' -Table $module
        $only = @($module.Keys | Where-Object { -not $public.ContainsKey($_) })
        $found = foreach ($file in $publicCode) {
            $text = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
            foreach ($m in [regex]::Matches($text, "(?:'|""|@|DynamicResource\s+)([a-zA-Z]+(?:\.[A-Za-z0-9]+)+)")) {
                $key = $m.Groups[1].Value
                if ($only -contains $key -or @($only | Where-Object { $_.StartsWith($key + '.') }).Count) { "$($file.Name): $key" }
            }
        }
        @($found | Select-Object -Unique) -join ', ' | Should Be ''
    }
    It 'the module''s texts are in both languages, with the same keys' {
        if (-not $hasRemote) { Set-TestInconclusive -Message 'no src\remote in this edition'; return }
        $tables = @{}
        foreach ($code in 'en', 'uk') {
            $tables[$code] = @{}
            ConvertTo-FlatTable -Node (Get-Content (Join-Path $remoteDir "lang\$code.json") -Raw -Encoding UTF8 | ConvertFrom-Json) -Prefix '' -Table $tables[$code]
        }
        @($tables.en.Keys | Where-Object { -not $tables.uk.ContainsKey($_) }) -join ', ' | Should Be ''
        @($tables.uk.Keys | Where-Object { -not $tables.en.ContainsKey($_) }) -join ', ' | Should Be ''
    }
    It 'the agent still packs the public files it runs (the one direction allowed: private uses public)' {
        if (-not $hasRemote) { Set-TestInconclusive -Message 'no agent in this edition'; return }
        $build = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Build-Agent.ps1') -Raw
        foreach ($pattern in 'src\engine\*.ps1', 'src\checks\*.Collect.ps1', 'src\fixes\Fix.Run.ps1') { $build | Should Match ([regex]::Escape("'$pattern'")) }
    }
}
