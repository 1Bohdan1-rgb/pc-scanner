. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# 1.2, step 4a: the Premium licence - Freemius' activation by key (src\premium\Freemius.ps1), the activation kept on this
# PC and its state (src\premium\License.ps1), the PRO lock that follows it (setup\ProUnlock.ps1), and the "Enter code"
# dialog. Nothing here goes over the network: every request goes to a stand-in (-Send).

Add-Type -AssemblyName PresentationFramework
$script:Configured = [pscustomobject]@{ ProductId = '12345'; PublicKey = 'PUBLIC-KEY-TEST'; Environment = 'production'; ApiBase = 'https://api.freemius.com/v1'; Problems = @() }

# A stand-in for the network: records each request, answers what the test says.
function New-FakeSend {
    param([object[]]$Answers)
    $script:Sent = New-Object Collections.ArrayList
    $script:Answers = New-Object Collections.Queue
    foreach ($a in $Answers) { $script:Answers.Enqueue($a) }
    {
        param([string]$Method, [string]$Url, [string]$Json, [string]$Token)
        [void]$script:Sent.Add(@{ Method = $Method; Url = $Url; Body = $(if ($Json) { $Json | ConvertFrom-Json } else { $null }); Token = $Token })
        $next = $script:Answers.Dequeue()
        if ($next -is [string] -and $next -eq 'NETWORK') { throw (New-Object Net.WebException 'The remote name could not be resolved: api.freemius.com') }
        $next
    }
}
function New-Answer { param([int]$Status, $Body) @{ Status = $Status; Content = ($Body | ConvertTo-Json -Depth 5 -Compress) } }
function New-FreemiusError { param([int]$Status, [string]$Code, [string]$Message) New-Answer -Status $Status -Body @{ error = @{ type = 'x'; message = $Message; code = $Code; http = $Status } } }

Describe 'Premium licence: the device id (Freemius uid)' {
    It '32 characters, lower-case hex: SHA-256 of "pcscanner:" + the machine id' {
        $uid = ConvertTo-FreemiusUid -MachineId 'ABCDEF01-2345-6789-ABCD-EF0123456789'
        $uid | Should Match '^[0-9a-f]{32}$'
        $sha = [Security.Cryptography.SHA256]::Create()
        $expected = (-join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes('pcscanner:abcdef01-2345-6789-abcd-ef0123456789')) | ForEach-Object { $_.ToString('x2') })).Substring(0, 32)
        $uid | Should Be $expected
    }
    It 'the same for this PC at every start; another machine id, another uid' {
        Get-FreemiusUid | Should Be (Get-FreemiusUid)
        ConvertTo-FreemiusUid -MachineId 'a' | Should Not Be (ConvertTo-FreemiusUid -MachineId 'b')
        ConvertTo-FreemiusUid -MachineId ' ABC ' | Should Be (ConvertTo-FreemiusUid -MachineId 'abc')      # case and spaces do not change it
    }
    It 'from Windows'' MachineGuid (the PC''s name only when it cannot be read)' {
        (Get-FreemiusMachineId).Source | Should Be 'MachineGuid'
    }
}

Describe 'Premium licence: the config' {
    It 'the shipped config: the product''s real values (product 46355, plan 82857, its public key), production' {
        $config = Read-FreemiusConfig -Path $script:PremiumConfigPath
        $config.ProductId | Should Be '46355'
        $config.PlanId | Should Be '82857'
        $config.PublicKey | Should Match '^pk_[0-9a-f]{29}$'
        Test-FreemiusConfigured -Config $config | Should Be $true
        $config.Environment | Should Be 'production'
        $config.ApiBase | Should Be 'https://api.freemius.com/v1'
    }
    It 'never a secret key: none in the config, a "secret" one is refused' {
        $raw = Get-Content -LiteralPath $script:PremiumConfigPath -Raw
        ($raw | ConvertFrom-Json).PSObject.Properties.Name -join ',' | Should Not Match '(?i)secret'
        $file = Join-Path $TestDrive 'fs.json'
        [IO.File]::WriteAllText($file, '{"productId":"1","secretKey":"S3CR3T-VALUE"}')
        (Read-FreemiusConfig -Path $file).Problems -join ' ' | Should Match 'secret'
        foreach ($f in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src\premium') -Filter *.ps1) {
            Get-Content -LiteralPath $f.FullName -Raw | Should Not Match 'secret_key\s*='
        }
    }
    It 'no Freemius secret key anywhere (app, config, tests); a public key only as the product''s own, in its config' {
        $roots = @((Join-Path $script:RepoRoot 'src'), (Join-Path $script:RepoRoot 'tests'))
        $own = (Get-Content -LiteralPath $script:PremiumConfigPath -Raw | ConvertFrom-Json).publicKey
        foreach ($file in Get-ChildItem -LiteralPath $roots -Recurse -File -Include *.ps1, *.json, *.xaml, *.cs) {
            $text = Get-Content -LiteralPath $file.FullName -Raw
            $text | Should Not Match '\bsk_[A-Za-z0-9]'
            foreach ($m in [regex]::Matches($text, '\bpk_[A-Za-z0-9]+')) {
                $file.FullName | Should Be $script:PremiumConfigPath
                $m.Value | Should Be $own
            }
        }
    }
    It 'configured = a real product id (digits); sandbox can be chosen' {
        Test-FreemiusConfigured -Config $script:Configured | Should Be $true
        $file = Join-Path $TestDrive 'fs2.json'
        [IO.File]::WriteAllText($file, '{"productId":"777","publicKey":"PUBLIC-KEY-TEST","environment":"sandbox"}')
        $c = Read-FreemiusConfig -Path $file
        Test-FreemiusConfigured -Config $c | Should Be $true
        $c.Environment | Should Be 'sandbox'
    }
    It 'not configured: nothing goes over the network, the answer says so' {
        $send = New-FakeSend -Answers @()
        $file = Join-Path $TestDrive 'placeholder.json'
        [IO.File]::WriteAllText($file, '{"productId":"PRODUCT_ID_PLACEHOLDER","planId":"PLAN_ID_PLACEHOLDER"}')
        $placeholder = Read-FreemiusConfig -Path $file
        (Invoke-FreemiusActivate -Config $placeholder -Uid ('a' * 32) -LicenseKey 'k' -Send $send).Error.Kind | Should Be 'config'
        $script:Sent.Count | Should Be 0
    }
}

Describe 'Premium licence: the three Freemius calls' {
    $uid = 'a' * 32
    It 'activate: POST .../products/{id}/licenses/activate.json, JSON uid + license_key + title (+ version), no Authorization' {
        $send = New-FakeSend -Answers @((New-Answer -Status 200 -Body @{ install_id = 987; install_api_token = 'tok'; license_plan_name = 'pro'; license_plan_id = 5 }))
        $r = Invoke-FreemiusActivate -Config $script:Configured -Uid $uid -LicenseKey '  KEY-1  ' -Title 'MY-PC' -Version '1.2.0' -Send $send
        $r.Ok | Should Be $true
        $r.InstallId | Should Be '987'
        $r.InstallApiToken | Should Be 'tok'
        $r.Plan | Should Be 'pro'
        $s = $script:Sent[0]
        $s.Method | Should Be 'POST'
        $s.Url | Should Be 'https://api.freemius.com/v1/products/12345/licenses/activate.json'
        $s.Body.uid | Should Be $uid
        $s.Body.license_key | Should Be 'KEY-1'
        $s.Body.title | Should Be 'MY-PC'
        $s.Body.version | Should Be '1.2.0'
        $s.Token | Should BeNullOrEmpty
    }
    It 'check: GET .../installs/{install_id}/license.json?uid=...&license_key=..., the install''s token as Bearer; is_cancelled and expiration (UTC)' {
        $send = New-FakeSend -Answers @((New-Answer -Status 200 -Body @{ is_cancelled = $false; expiration = '2027-01-31 10:20:30'; environment = 0 }))
        $r = Test-FreemiusLicense -Config $script:Configured -Uid $uid -InstallId '987' -InstallApiToken 'tok' -LicenseKey 'K Y' -Send $send
        $r.Ok | Should Be $true
        $r.Cancelled | Should Be $false
        $r.Expiration | Should Be ([datetime]::new(2027, 1, 31, 10, 20, 30, [DateTimeKind]::Utc))
        $s = $script:Sent[0]
        $s.Method | Should Be 'GET'
        $s.Url | Should Be "https://api.freemius.com/v1/products/12345/installs/987/license.json?uid=$uid&license_key=K%20Y"
        $s.Token | Should Be 'tok'
    }
    It 'check: a lifetime licence (no expiration), and a cancelled one' {
        $send = New-FakeSend -Answers @((New-Answer -Status 200 -Body @{ is_cancelled = $false; expiration = $null }), (New-Answer -Status 200 -Body @{ is_cancelled = $true; expiration = $null }))
        (Test-FreemiusLicense -Config $script:Configured -Uid $uid -InstallId '1' -InstallApiToken 't' -LicenseKey 'k' -Send $send).Expiration | Should Be $null
        (Test-FreemiusLicense -Config $script:Configured -Uid $uid -InstallId '1' -InstallApiToken 't' -LicenseKey 'k' -Send $send).Cancelled | Should Be $true
    }
    It 'deactivate: POST .../licenses/deactivate.json, JSON uid + install_id + license_key' {
        $send = New-FakeSend -Answers @((New-Answer -Status 200 -Body @{ id = 987; is_active = $false }))
        (Invoke-FreemiusDeactivate -Config $script:Configured -Uid $uid -InstallId '987' -LicenseKey 'KEY' -InstallApiToken 'tok' -Send $send).Ok | Should Be $true
        $s = $script:Sent[0]
        $s.Url | Should Be 'https://api.freemius.com/v1/products/12345/licenses/deactivate.json'
        $s.Body.uid | Should Be $uid; $s.Body.install_id | Should Be '987'; $s.Body.license_key | Should Be 'KEY'
    }
    It 'what went wrong, in kinds the app has words for' {
        $cases = @(
            @{ Answer = (New-FreemiusError -Status 400 -Code 'license_utilized' -Message 'License quota has reached maximum capacity.'); Kind = 'utilized' }
            @{ Answer = (New-FreemiusError -Status 400 -Code 'license_activated' -Message 'License is already activated on the given install.'); Kind = 'activated' }
            @{ Answer = (New-FreemiusError -Status 400 -Code 'license_expired' -Message 'License has already expired.'); Kind = 'expired' }
            @{ Answer = (New-FreemiusError -Status 400 -Code 'invalid_license_key' -Message 'Invalid license key.'); Kind = 'invalid' }
            @{ Answer = (New-FreemiusError -Status 404 -Code 'whatever' -Message 'The requested resource was not found.'); Kind = 'invalid' }
            @{ Answer = 'NETWORK'; Kind = 'network' }
            @{ Answer = (New-FreemiusError -Status 500 -Code 'server' -Message 'Oops'); Kind = 'other' }
        )
        foreach ($case in $cases) {
            $send = New-FakeSend -Answers @($case.Answer)
            $r = Invoke-FreemiusActivate -Config $script:Configured -Uid $uid -LicenseKey 'k' -Send $send
            $r.Ok | Should Be $false
            $r.Error.Kind | Should Be $case.Kind
        }
    }
    It 'an answer without install_id / token is not taken as activated' {
        $send = New-FakeSend -Answers @((New-Answer -Status 200 -Body @{ install_id = 1 }))
        (Invoke-FreemiusActivate -Config $script:Configured -Uid $uid -LicenseKey 'k' -Send $send).Ok | Should Be $false
    }
}

Describe 'Premium licence: the activation as the background job runs it (Invoke-FreemiusActivation)' {
    $file = Join-Path $TestDrive 'fs.json'
    [IO.File]::WriteAllText($file, '{"productId":"12345","publicKey":"PUBLIC-KEY-TEST","environment":"production"}')
    It 'activate, then read the licence once for its end date' {
        $send = New-FakeSend -Answers @((New-Answer -Status 200 -Body @{ install_id = 5; install_api_token = 't'; license_plan_name = 'pro' }), (New-Answer -Status 200 -Body @{ is_cancelled = $false; expiration = '2027-02-01 00:00:00' }))
        $r = Invoke-FreemiusActivation -ConfigPath $file -Uid ('b' * 32) -LicenseKey 'K' -Send $send
        $r.Ok | Should Be $true; $r.Checked | Should Be $true
        $r.Expiration.Year | Should Be 2027
        $script:Sent.Count | Should Be 2
        $script:Sent[1].Token | Should Be 't'
    }
    It 'a check that fails right after a good activation does not undo it' {
        $send = New-FakeSend -Answers @((New-Answer -Status 200 -Body @{ install_id = 5; install_api_token = 't' }), 'NETWORK')
        $r = Invoke-FreemiusActivation -ConfigPath $file -Uid ('b' * 32) -LicenseKey 'K' -Send $send
        $r.Ok | Should Be $true; $r.Checked | Should Be $false; $r.Expiration | Should Be $null
    }
    It 'a refused activation: no check at all' {
        $send = New-FakeSend -Answers @((New-FreemiusError -Status 400 -Code 'license_utilized' -Message 'quota'))
        (Invoke-FreemiusActivation -ConfigPath $file -Uid ('b' * 32) -LicenseKey 'K' -Send $send).Error.Kind | Should Be 'utilized'
        $script:Sent.Count | Should Be 1
    }
}

Describe 'Premium licence: kept on this PC (never as plain text)' {
    $path = Join-Path $TestDrive 'store\premium-licence.dat'
    $now = [datetime]::new(2026, 12, 2, 12, 0, 0, [DateTimeKind]::Utc)
    $activation = New-PremiumActivation -Answer ([pscustomobject]@{ InstallId = '987'; InstallApiToken = 'TOKEN-SECRET-123'; Plan = 'pro'; Expiration = $now.AddDays(30); Cancelled = $false }) -Uid ('c' * 32) -LicenseKey ' LICENSE-KEY-ABC ' -Now $now
    It 'its fields: uuid, install_id, install_api_token, license_key, expiration, last_check (and last_ok, activated, plan, cancelled)' {
        foreach ($name in 'uuid', 'install_id', 'install_api_token', 'license_key', 'expiration', 'last_check', 'last_ok', 'activated', 'plan', 'cancelled') {
            $activation.PSObject.Properties.Name -contains $name | Should Be $true
        }
        $activation.license_key | Should Be 'LICENSE-KEY-ABC'
        $activation.last_ok | Should Be '2026-12-02T12:00:00Z'
    }
    It 'saved and read back; the file has neither the key nor the token as text' {
        Save-PremiumActivation -Activation $activation -Path $path
        $text = [IO.File]::ReadAllText($path)
        $text | Should Not Match 'LICENSE-KEY-ABC|TOKEN-SECRET-123|install_id'
        $back = Read-PremiumActivation -Path $path
        $back.license_key | Should Be 'LICENSE-KEY-ABC'
        $back.install_api_token | Should Be 'TOKEN-SECRET-123'
        $back.install_id | Should Be '987'
    }
    It 'nothing kept, or a file that cannot be read: none' {
        Read-PremiumActivation -Path (Join-Path $TestDrive 'nothing.dat') | Should Be $null
        $bad = Join-Path $TestDrive 'bad.dat'; [IO.File]::WriteAllText($bad, 'not protected')
        Read-PremiumActivation -Path $bad | Should Be $null
    }
    It 'by default in %LOCALAPPDATA%\PCScanner\premium-licence.dat (the tests use their own)' {
        $default = (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\premium\License.ps1') -Raw)
        $default | Should Match ([regex]::Escape("[IO.Path]::Combine([Environment]::GetFolderPath('LocalApplicationData'), 'PCScanner', 'premium-licence.dat')"))
        $default | Should Match 'DataProtectionScope\]::CurrentUser'
        $script:PremiumStorePath | Should Match ([regex]::Escape($script:TestTemp))
    }
}

Describe 'Premium licence: its state - and the 7 days of grace without a connection' {
    $now = [datetime]::new(2026, 12, 2, 12, 0, 0, [DateTimeKind]::Utc)
    $make = { param($LastOk, $LastCheck, $Expiration, [bool]$Cancelled) [pscustomobject]@{ uuid = 'u'; install_id = '1'; install_api_token = 't'; license_key = 'k'
            last_ok = (ConvertTo-PremiumTime $LastOk); last_check = (ConvertTo-PremiumTime $LastCheck); expiration = (ConvertTo-PremiumTime $Expiration); cancelled = $Cancelled } }
    It 'nothing kept: none (locked)' {
        $s = Get-PremiumLicenseState -Activation $null -Now $now
        $s.State | Should Be 'none'; $s.Unlocked | Should Be $false
    }
    It 'checked today: active' {
        $s = Get-PremiumLicenseState -Activation (& $make $now.AddHours(-2) $now.AddHours(-2) $now.AddDays(20) $false) -Now $now
        $s.State | Should Be 'active'; $s.Unlocked | Should Be $true
    }
    It 'no connection since a good check 3 days ago: grace - PRO goes on, until 7 days after that check' {
        $s = Get-PremiumLicenseState -Activation (& $make $now.AddDays(-3) $now.AddHours(-1) $now.AddDays(20) $false) -Now $now
        $s.State | Should Be 'grace'; $s.Unlocked | Should Be $true
        $s.GraceUntil | Should Be $now.AddDays(4)
    }
    It 'no good check for more than 7 days: lapsed - no subscription until one succeeds' {
        $s = Get-PremiumLicenseState -Activation (& $make $now.AddDays(-8) $now.AddHours(-1) $now.AddDays(20) $false) -Now $now
        $s.State | Should Be 'lapsed'; $s.Unlocked | Should Be $false
        (Get-PremiumLicenseState -Activation (& $make $now.AddDays(-7).AddMinutes(1) $now $now.AddDays(20) $false) -Now $now).Unlocked | Should Be $true
    }
    It 'past its end date: expired; cancelled by the seller: cancelled - both locked' {
        (Get-PremiumLicenseState -Activation (& $make $now $now $now.AddMinutes(-1) $false) -Now $now).State | Should Be 'expired'
        (Get-PremiumLicenseState -Activation (& $make $now $now $now.AddDays(10) $true) -Now $now).State | Should Be 'cancelled'
        (Get-PremiumLicenseState -Activation (& $make $now $now $null $false) -Now $now).State | Should Be 'active'      # lifetime
    }
    It 'a check is due at the start, then once a day' {
        $fresh = & $make $now $now.AddHours(-5) $null $false
        Test-PremiumCheckDue -Activation $fresh -Now $now | Should Be $false
        Test-PremiumCheckDue -Activation $fresh -Now $now -Force | Should Be $true
        Test-PremiumCheckDue -Activation (& $make $now $now.AddHours(-25) $null $false) -Now $now | Should Be $true
        Test-PremiumCheckDue -Activation $null -Now $now -Force | Should Be $false
    }
    It 'a check folded in: ok = last_ok now; no network = last_check only (grace counts on); invalid / expired / cancelled = cancelled' {
        $kept = & $make $now.AddDays(-2) $now.AddDays(-2) $now.AddDays(20) $false
        $ok = Update-PremiumActivationFromCheck -Activation $kept -Answer ([pscustomobject]@{ Ok = $true; Cancelled = $false; Expiration = $now.AddDays(40) }) -Now $now
        $ok.last_ok | Should Be (ConvertTo-PremiumTime $now); (ConvertFrom-PremiumTime $ok.expiration) | Should Be $now.AddDays(40)
        $off = Update-PremiumActivationFromCheck -Activation $kept -Answer ([pscustomobject]@{ Ok = $false; Error = [pscustomobject]@{ Kind = 'network' } }) -Now $now
        $off.last_ok | Should Be $kept.last_ok; $off.last_check | Should Be (ConvertTo-PremiumTime $now); $off.cancelled | Should Be $false
        (Get-PremiumLicenseState -Activation $off -Now $now).State | Should Be 'grace'
        $gone = Update-PremiumActivationFromCheck -Activation $kept -Answer ([pscustomobject]@{ Ok = $false; Error = [pscustomobject]@{ Kind = 'invalid' } }) -Now $now
        $gone.cancelled | Should Be $true
    }
}

Describe 'Premium licence: the PRO lock follows it - after the owner''s key and the demo switch' {
    It 'a licence that is active or in grace: PRO unlocked, source licence' {
        $r = Resolve-ProUnlock -AppRoot (Join-Path $TestDrive 'app') -Edition 'Public' -EnvValue '' -Licence { [pscustomobject]@{ Unlocked = $true; State = 'grace' } }
        $r.Unlocked | Should Be $true; $r.Source | Should Be 'licence'
    }
    It 'lapsed / expired / none: locked, and it says why' {
        $r = Resolve-ProUnlock -AppRoot (Join-Path $TestDrive 'app') -Edition 'Public' -EnvValue '' -Licence { [pscustomobject]@{ Unlocked = $false; State = 'lapsed' } }
        $r.Unlocked | Should Be $false; $r.Detail | Should Match 'lapsed'
        (Resolve-ProUnlock -AppRoot (Join-Path $TestDrive 'app') -Edition 'Public' -EnvValue '' -Licence { $null }).Unlocked | Should Be $false
    }
    It 'the demo switch (PCSCANNER_DEMO_UNLOCK) still opens PRO in the owner''s working copy - before any licence' {
        $app = Join-Path $TestDrive 'own'; [void](New-Item -ItemType Directory (Join-Path $app '.git') -Force)
        $r = Resolve-ProUnlock -AppRoot $app -Edition 'Full' -EnvValue 'yes' -Licence { throw 'not asked' }
        $r.Unlocked | Should Be $true; $r.Source | Should Be 'env'
    }
    It 'the tests run locked whatever is kept here: their store is their own' {
        Test-ProUnlocked | Should Be $false
    }
}

Describe 'Premium licence: what the dialog does with a key' {
    It 'a key as typed or pasted: taken as is - only the spaces at its two ends go; nothing typed = no key' {
        ConvertTo-PremiumLicenseKey -Text '  A1B2-C3D4-E5F6-G7H8-J9K0  ' | Should Be 'A1B2-C3D4-E5F6-G7H8-J9K0'
        ConvertTo-PremiumLicenseKey -Text "`t key with inside spaces `r`n" | Should Be 'key with inside spaces'
        ConvertTo-PremiumLicenseKey -Text ('x' * 400) | Should Be ('x' * 400)      # no length rule either
        ConvertTo-PremiumLicenseKey -Text '   ' | Should Be $null
        ConvertTo-PremiumLicenseKey -Text '' | Should Be $null
    }
    It 'a real Freemius key - with : = # % ; and any prefix - passes everything unchanged: the field, the activation, the check, the store' {
        $key = ('s' + 'k_') + '7Fq:Lm=Wx#Pz%Rt;Kd9'      # (made here: no key in that form is written in the sources)
        ConvertTo-PremiumLicenseKey -Text "  $key  " | Should Be $key
        # the activation: in the JSON body exactly
        $send = New-FakeSend -Answers @((New-Answer -Status 200 -Body @{ install_id = 7; install_api_token = 't' }), (New-Answer -Status 200 -Body @{ is_cancelled = $false; expiration = $null }))
        $file = Join-Path $TestDrive 'real.json'
        [IO.File]::WriteAllText($file, '{"productId":"46355","planId":"82857"}')
        $r = Invoke-FreemiusActivation -ConfigPath $file -Uid ('d' * 32) -LicenseKey $key -Send $send
        $r.Ok | Should Be $true
        $script:Sent[0].Body.license_key | Should Be $key
        # the check: in the query, every special character escaped, nothing dropped
        $script:Sent[1].Url | Should Match ([regex]::Escape('&license_key=' + [Uri]::EscapeDataString($key)) + '$')
        $script:Sent[1].Url | Should Match '%3A.*%3D.*%23.*%25.*%3B'
        # kept and read back, and recognised as the same key on this PC
        $path = Join-Path $TestDrive 'real\premium-licence.dat'
        Save-PremiumActivation -Path $path -Activation (New-PremiumActivation -Answer $r -Uid ('d' * 32) -LicenseKey $key)
        (Read-PremiumActivation -Path $path).license_key | Should Be $key
        Get-PremiumActivationPlan -LicenseKey $key -Kept (Read-PremiumActivation -Path $path) -Uid ('d' * 32) | Should Be 'reuse'
    }
    It 'the field itself takes such a key: no length or character limit, and "Activate" is on' {
        (Get-Content -LiteralPath $script:Paths.PremiumActivateXaml -Raw) | Should Not Match 'MaxLength'
        (Get-Command ConvertTo-PremiumLicenseKey).Definition | Should Not Match '-match|Length -gt|Replace\('
    }
    It 'one PC, one activation: the key kept for this PC is not activated again (a check instead) - Freemius'' quota is not spent twice' {
        $kept = [pscustomobject]@{ license_key = 'KEY'; uuid = 'u1' }
        Get-PremiumActivationPlan -LicenseKey 'KEY' -Kept $kept -Uid 'u1' | Should Be 'reuse'
        Get-PremiumActivationPlan -LicenseKey 'OTHER' -Kept $kept -Uid 'u1' | Should Be 'activate'
        Get-PremiumActivationPlan -LicenseKey 'KEY' -Kept $kept -Uid 'u2' | Should Be 'activate'
        Get-PremiumActivationPlan -LicenseKey 'KEY' -Kept $null -Uid 'u1' | Should Be 'activate'
        Get-PremiumActivationPlan -LicenseKey '' -Kept $null -Uid 'u1' | Should Be 'empty'
    }
    It 'the words for each error, in both languages, never blaming' {
        foreach ($lang in 'en', 'uk') {
            Set-Language -Code $lang
            try {
                foreach ($kind in 'empty', 'network', 'invalid', 'utilized', 'activated', 'expired', 'cancelled', 'config') {
                    $text = Get-PremiumErrorText -ErrorInfo @{ Kind = $kind; Message = 'x' }
                    $text | Should Not Match '^premium\.|\{'
                    $text | Should Not Match '(?i)your fault|wrong code you|ви помилились'
                }
                Get-PremiumErrorText -ErrorInfo @{ Kind = 'strange'; Message = 'Server said no' } | Should Match 'Server said no'
            }
            finally { Set-Language -Code 'en' }
        }
        Get-PremiumErrorText -ErrorInfo @{ Kind = 'utilized' } | Should Match 'another PC'
        Get-PremiumErrorText -ErrorInfo @{ Kind = 'network' } | Should Match 'No connection'
    }
}

Describe 'Premium licence: the "Enter code" dialog and its states' {
    $saved = $script:UI
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Update-UiStrings
    try {
        $ui = New-PremiumActivateDialog
        It 'empty: the field, the hint, "Activate" waiting for a code' {
            $ui.PremiumActivateState | Should Be 'empty'
            $ui.PremiumKeyBox.IsEnabled | Should Be $true
            $ui.PremiumActivateButtonText.Text | Should Be 'Activate'
            $ui.PremiumActivateButton.IsEnabled | Should Be $false
            $ui.PremiumActivateHint.Visibility | Should Be 'Visible'
            $ui.PremiumActivateProgress.Visibility | Should Be 'Collapsed'
            $ui.PremiumActivateDone.Visibility | Should Be 'Collapsed'
            $ui.PremiumActivateError.Visibility | Should Be 'Collapsed'
            $ui.PremiumActivateImage.Source | Should Not BeNullOrEmpty
            $ui.PremiumKeyBox.Text = 'A1B2-C3D4-E5F6-G7H8-J9K0'
            $ui.PremiumActivateButton.IsEnabled | Should Be $true
            $ui.PremiumKeyBox.Text = ('s' + 'k_') + '7Fq:Lm=Wx#Pz%Rt;Kd9'
            $ui.PremiumActivateButton.IsEnabled | Should Be $true
        }
        It 'activating: the field and the button wait, the line runs' {
            Set-PremiumActivateState -UI $ui -State 'activating'
            $ui.PremiumKeyBox.IsEnabled | Should Be $false
            $ui.PremiumActivateButton.IsEnabled | Should Be $false
            $ui.PremiumActivateButtonText.Text | Should Be 'Activating...'
            $ui.PremiumActivateProgress.Visibility | Should Be 'Visible'
        }
        It 'error: the words, "Try again"' {
            Set-PremiumActivateState -UI $ui -State 'error' -Message (Get-PremiumErrorText -ErrorInfo @{ Kind = 'invalid' })
            $ui.PremiumActivateError.Visibility | Should Be 'Visible'
            $ui.PremiumActivateErrorText.Text | Should Match 'not found'
            $ui.PremiumActivateButtonText.Text | Should Be 'Try again'
            $ui.PremiumActivateButton.IsEnabled | Should Be $true
            $ui.PremiumKeyBox.IsEnabled | Should Be $true
        }
        It 'done: "Activated", no button to press again, "Done" to close' {
            Set-PremiumActivateState -UI $ui -State 'done'
            $ui.PremiumActivateDone.Visibility | Should Be 'Visible'
            $ui.PremiumActivateButton.Visibility | Should Be 'Collapsed'
            $ui.PremiumKeyBox.IsEnabled | Should Be $false
            $ui.PremiumActivateCloseText.Text | Should Be 'Done'
            $ui.PremiumActivateError.Visibility | Should Be 'Collapsed'
        }
        $ui.Root.Close()
    }
    finally { $script:UI = $saved }
    It 'reached from the Premium panel: "Already have a code? Enter code"' {
        (Get-Content -LiteralPath $script:Paths.PremiumXaml -Raw) | Should Match 'x:Name="PremiumEnterCodeLink"'
        (Get-Command New-PremiumDialog).Definition | Should Match ([regex]::Escape('$ui.PremiumEnterCodeLink.add_Click({ param($sender, $e) Invoke-UiAction { Show-PremiumActivateDialog -Owner ([Windows.Window]::GetWindow($sender)) } })'))
        Get-Text -Key 'premium.panel.enterCode' | Should Be 'Enter code'
    }
}

Describe 'Premium licence: the activation from the dialog (in the background)' {
    $saved = @{ UI = $script:UI; Store = $script:PremiumStorePath }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Update-UiStrings
    $script:PremiumStorePath = Join-Path $TestDrive 'flow\premium-licence.dat'
    Mock Write-Log { }
    Mock Start-BackgroundJob { @{ Command = $Command; Parameters = $Parameters } }
    Mock Start-UiTask { $script:Task = @{ Job = $Job; OnDone = $OnDone; Context = $Context } }
    Mock Update-PremiumAfterLicenceChange { }
    try {
        Context 'a new key' {
            It 'activates in the background (Invoke-FreemiusActivation) with this PC''s uid and name; the dialog shows "activating"' {
                $ui = New-PremiumActivateDialog
                $ui.PremiumKeyBox.Text = '  NEW-KEY  '
                Start-PremiumActivation -UI $ui
                $script:Task.Job.Command | Should Be 'Invoke-FreemiusActivation'
                $script:Task.Job.Parameters.LicenseKey | Should Be 'NEW-KEY'
                $script:Task.Job.Parameters.Uid | Should Be (Get-FreemiusUid)
                $script:Task.Job.Parameters.Title | Should Be ([Environment]::MachineName)
                $script:Task.OnDone | Should Be 'Complete-PremiumActivation'
                $ui.PremiumActivateState | Should Be 'activating'
                $ui.Root.Close()
            }
            It 'activated: kept on this PC, "Activated", and PRO decided again (then Guardian starts)' {
                $ui = New-PremiumActivateDialog
                $answer = [pscustomobject]@{ Ok = $true; InstallId = '42'; InstallApiToken = 'tok'; Plan = 'pro'; Expiration = $null; Cancelled = $false; Checked = $true }
                Complete-PremiumActivation -Output @($answer) -Context @{ UI = $ui; Uid = (Get-FreemiusUid); Key = 'NEW-KEY' }
                $ui.PremiumActivateState | Should Be 'done'
                (Read-PremiumActivation).install_id | Should Be '42'
                (Get-PremiumLicenseState -Activation (Read-PremiumActivation)).State | Should Be 'active'
                Assert-MockCalled Update-PremiumAfterLicenceChange -Times 1 -Exactly -Scope It
                $ui.Root.Close()
            }
            It 'refused: the error in words, nothing kept changes' {
                $ui = New-PremiumActivateDialog
                Complete-PremiumActivation -Output @([pscustomobject]@{ Ok = $false; Error = [pscustomobject]@{ Kind = 'utilized'; Message = 'quota' } }) -Context @{ UI = $ui; Uid = 'u'; Key = 'K2' }
                $ui.PremiumActivateState | Should Be 'error'
                $ui.PremiumActivateErrorText.Text | Should Match 'another PC'
                (Read-PremiumActivation).license_key | Should Be 'NEW-KEY'
                Assert-MockCalled Update-PremiumAfterLicenceChange -Times 0 -Exactly -Scope It
                $ui.Root.Close()
            }
        }
        Context 'the same key again on this PC' {
            It 'no new activation: a check (Invoke-FreemiusCheck) with the kept install' {
                Save-PremiumActivation -Activation (New-PremiumActivation -Answer ([pscustomobject]@{ InstallId = '42'; InstallApiToken = 'tok'; Plan = 'pro' }) -Uid (Get-FreemiusUid) -LicenseKey 'NEW-KEY')
                $ui = New-PremiumActivateDialog
                $ui.PremiumKeyBox.Text = 'NEW-KEY'
                Start-PremiumActivation -UI $ui
                $script:Task.Job.Command | Should Be 'Invoke-FreemiusCheck'
                $script:Task.Job.Parameters.InstallId | Should Be '42'
                $script:Task.OnDone | Should Be 'Complete-PremiumReuse'
                $ui.Root.Close()
            }
        }
    }
    finally { $script:UI = $saved.UI; $script:PremiumStorePath = $saved.Store }
}

Describe 'Premium licence: checked at the start and once a day' {
    It 'Initialize-App (not in demo mode): the manage line from the licence, a check now, the daily look - before Guardian''s auto-start' {
        $app = (Get-Command Initialize-App).Definition
        $else = $app.IndexOf('else {', $app.IndexOf('if ($script:DemoMode) {'))
        $sub = $app.IndexOf('Set-PremiumSubscriptionFromLicence'); $check = $app.IndexOf('[void](Invoke-PremiumLicenseCheck -Force)'); $daily = $app.IndexOf('Start-PremiumLicenseSchedule')
        $guardian = $app.IndexOf('[void](Invoke-GuardianAutoStart)')
        foreach ($at in $sub, $check, $daily) { $at | Should BeGreaterThan $else; $at | Should BeLessThan $guardian }
    }
    It 'the check runs in the background and only when due' {
        Mock Start-BackgroundJob { throw 'nothing kept: no check' }
        $savedStore = $script:PremiumStorePath
        try {
            $script:PremiumStorePath = Join-Path $TestDrive 'none\premium-licence.dat'
            Invoke-PremiumLicenseCheck -Force | Should Be $false
        }
        finally { $script:PremiumStorePath = $savedStore }
        (Get-Command Invoke-PremiumLicenseCheck).Definition | Should Match "Start-BackgroundJob -Dedicated -Files @\(\`$script:Paths.FreemiusClient\) -Command 'Invoke-FreemiusCheck'"
    }
    It 'the manage block''s line for a licence without an end date (lifetime)' {
        $v = Get-PremiumManageView -Subscription @{ ActiveUntil = $null; Licence = $true } -GuardianState 'running'
        $v.LineKey | Should Be 'premium.manage.activeLicence'
    }
}
