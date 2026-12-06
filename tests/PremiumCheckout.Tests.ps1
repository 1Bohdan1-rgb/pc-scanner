. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# 1.2, step 4b: "Try 7 days free" opens Freemius' own secure page in the default browser:
#   https://checkout.freemius.com/app/{productId}/plan/{planId}/?trial=free     (the paid trial is kept in the config)
# built from src\config\freemius.json. Sandbox only from the owner's local override (freemius.local.json: gitignored,
# never released; its token made with the Secret Key on the owner's own PC, tools\New-FreemiusSandboxToken.ps1 - the
# app never has that key). After it, the code comes by e-mail and goes into "Enter code" (step 4a). Nothing here opens a
# browser for real.

Add-Type -AssemblyName PresentationFramework
$script:Token = 'a' * 32

# A config in a folder of its own (its local override, if any, next to it). Returns the config's path.
function New-CheckoutConfig {
    param([string]$ProductId = '46355', [string]$PlanId = '82857', [string]$Trial = 'free', [string]$Spare = 'paid', [hashtable]$Local)
    $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory $folder)
    $file = Join-Path $folder 'freemius.json'
    [IO.File]::WriteAllText($file, ([ordered]@{ productId = $ProductId; planId = $PlanId; publicKey = 'PUBLIC-KEY-TEST'; checkoutTrial = $Trial; checkoutTrialSpare = $Spare; environment = 'production' } | ConvertTo-Json))
    if ($Local) { [IO.File]::WriteAllText((Join-Path $folder 'freemius.local.json'), ($Local | ConvertTo-Json)) }
    $file
}

Describe 'Premium checkout: the link to Freemius'' secure page' {
    It 'the button: https://checkout.freemius.com/app/{productId}/plan/{planId}/?trial=free - nothing else in it' {
        $url = Get-FreemiusCheckoutUrl -Config (Read-FreemiusConfig -Path (New-CheckoutConfig))
        $url | Should Be 'https://checkout.freemius.com/app/46355/plan/82857/?trial=free'
        $url | Should Not Match 'pricing_id|public_key|sandbox|s_ctx_ts|/product/'
        Test-FreemiusCheckoutUrl -Url $url | Should Be $true
    }
    It 'the paid trial is kept in the config for later - the button never uses it' {
        $config = Read-FreemiusConfig -Path (New-CheckoutConfig)
        $config.CheckoutTrial | Should Be 'free'
        $config.CheckoutTrialSpare | Should Be 'paid'
        Get-FreemiusCheckoutUrl -Config $config -Trial $config.CheckoutTrialSpare | Should Be 'https://checkout.freemius.com/app/46355/plan/82857/?trial=paid'
        (Get-Command Open-PremiumCheckout).Definition | Should Not Match 'CheckoutTrialSpare|-Trial'
    }
    It 'sandbox only from the local override: the same page + sandbox={token}&s_ctx_ts={time} - the switch really changes the link' {
        $config = Read-FreemiusConfig -Path (New-CheckoutConfig -Local @{ environment = 'sandbox'; sandboxToken = $script:Token; sandboxTimestamp = '1764670000' })
        $config.Local | Should Be $true
        Get-FreemiusCheckoutUrl -Config $config | Should Be ('https://checkout.freemius.com/app/46355/plan/82857/?trial=free&sandbox={0}&s_ctx_ts=1764670000' -f $script:Token)
    }
    It 'a sandbox token in the main config is never used (it belongs in the local override only)' {
        $file = New-CheckoutConfig
        $json = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
        $json | Add-Member -NotePropertyName sandboxToken -NotePropertyValue $script:Token
        $json | Add-Member -NotePropertyName sandboxTimestamp -NotePropertyValue '1764670000'
        $json.environment = 'sandbox'
        [IO.File]::WriteAllText($file, ($json | ConvertTo-Json))
        $config = Read-FreemiusConfig -Path $file
        $config.SandboxToken | Should BeNullOrEmpty
        Get-FreemiusCheckoutUrl -Config $config | Should Be $null      # sandbox without its token: not configured, never a half link
    }
    It 'the local override can only switch the sandbox - never the product or the plan' {
        $config = Read-FreemiusConfig -Path (New-CheckoutConfig -Local @{ productId = '999'; planId = '1'; environment = 'production' })
        $config.ProductId | Should Be '46355'; $config.PlanId | Should Be '82857'
    }
    It 'not configured (a placeholder product or plan): no link' {
        Get-FreemiusCheckoutUrl -Config (Read-FreemiusConfig -Path (New-CheckoutConfig -PlanId 'PLAN_ID_PLACEHOLDER')) | Should Be $null
        Get-FreemiusCheckoutUrl -Config (Read-FreemiusConfig -Path (New-CheckoutConfig -ProductId 'PRODUCT_ID_PLACEHOLDER')) | Should Be $null
    }
    It 'the shipped config: the product''s real values - the button opens exactly the free trial of plan 82857' {
        $config = Read-FreemiusConfig -Path $script:PremiumConfigPath
        $config.ProductId | Should Be '46355'
        $config.PlanId | Should Be '82857'
        $config.Environment | Should Be 'production'
        Get-FreemiusCheckoutUrl -Config $config | Should Be 'https://checkout.freemius.com/app/46355/plan/82857/?trial=free'
        Get-FreemiusCheckoutUrl -Config $config -Trial $config.CheckoutTrialSpare | Should Be 'https://checkout.freemius.com/app/46355/plan/82857/?trial=paid'
        $raw = Get-Content -LiteralPath $script:PremiumConfigPath -Raw | ConvertFrom-Json
        $raw.PSObject.Properties.Name -join ',' | Should Not Match '(?i)sandbox|secret|pricing'
    }
    It 'the local override is never committed and never released' {
        if (-not (Test-DevFile 'tools\Export-Public.ps1')) { Set-TestInconclusive -Message 'no tools\ in this edition'; return }
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot '.gitignore') -Raw) | Should Match ([regex]::Escape('src/config/freemius.local.json'))
        $export = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Export-Public.ps1') -Raw
        $export | Should Match ([regex]::Escape("`$neverFiles = @('src\config\freemius.local.json')"))
        $export | Should Match ([regex]::Escape('if ($neverFiles -contains $relative) { continue }'))
    }
    It 'only Freemius'' own https checkout (/app/...) is ever taken as a link to open' {
        Test-FreemiusCheckoutUrl -Url 'https://checkout.freemius.com/app/1/plan/2/?trial=free' | Should Be $true
        foreach ($bad in 'http://checkout.freemius.com/app/1/plan/2/?trial=free', 'https://checkout.freemius.com.evil.example/app/1/plan/2/?x',
            'https://checkout.freemius.com/product/1/plan/2/?trial=free', 'file:///C:/x', '', 'https://example.com/?https://checkout.freemius.com/app/1/plan/2/?') {
            Test-FreemiusCheckoutUrl -Url $bad | Should Be $false
        }
    }
}

Describe 'Premium checkout: "Try 7 days free" (Open-PremiumCheckout)' {
    $saved = $script:UI
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Update-UiStrings
    Mock Write-Log { }
    try {
        It 'the shipped config: the free trial opened in the default browser, and the panel says the code comes by e-mail ("Enter code")' {
            $notice = New-Object Windows.Controls.TextBlock; $notice.Visibility = 'Collapsed'
            $script:Opened = @()
            $url = Open-PremiumCheckout -Notice $notice -Open { param($Url) $script:Opened += $Url }
            @($script:Opened) | Should Be 'https://checkout.freemius.com/app/46355/plan/82857/?trial=free'
            $url | Should Be $script:Opened[0]
            $notice.Visibility | Should Be 'Visible'
            $notice.Text | Should Be (Get-Text -Key 'premium.panel.opened')
            $notice.Text | Should Match 'Enter code'
        }
        It 'not configured: nothing opened, the panel says so' {
            $notice = New-Object Windows.Controls.TextBlock
            $script:Opened = @()
            Open-PremiumCheckout -Notice $notice -ConfigPath (New-CheckoutConfig -PlanId 'PLAN_ID_PLACEHOLDER') -Open { param($Url) $script:Opened += $Url } | Should Be $null
            $script:Opened.Count | Should Be 0
            $notice.Text | Should Be (Get-Text -Key 'premium.panel.notConfigured')
        }
        It 'the browser could not be opened: the link is given to copy' {
            $notice = New-Object Windows.Controls.TextBlock
            [void](Open-PremiumCheckout -Notice $notice -ConfigPath (New-CheckoutConfig) -Open { throw 'no browser' })
            $notice.Text | Should Match ([regex]::Escape('https://checkout.freemius.com/app/46355/plan/82857/?trial=free'))
        }
        It 'the default way to open it: Start-Process with the link itself (the default browser)' {
            Mock Start-Process { $script:StartedLink = $FilePath }
            $notice = New-Object Windows.Controls.TextBlock
            [void](Open-PremiumCheckout -Notice $notice -ConfigPath (New-CheckoutConfig))
            $script:StartedLink | Should Be 'https://checkout.freemius.com/app/46355/plan/82857/?trial=free'
        }
        It 'the panel''s button is wired to it' {
            (Get-Command New-PremiumDialog).Definition | Should Match ([regex]::Escape('$ui.PremiumTrialButton.add_Click({ param($sender, $e) Invoke-UiAction { Open-PremiumCheckout -Notice $sender.Tag } })'))
            Get-Command Show-PremiumTrialNotice -ErrorAction SilentlyContinue | Should BeNullOrEmpty
        }
    }
    finally { $script:UI = $saved }
}

Describe 'Premium checkout: the words' {
    It 'step 1 says a secure Freemius page opens (a trial is not "a payment form")' {
        Get-Text -Key 'premium.panel.steps.trial' | Should Be 'You press "Try 7 days" - a secure Freemius page opens.'
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'premium.panel.steps.trial' | Should Be 'Натискаєте «Спробувати 7 днів» — відкривається захищена сторінка Freemius.'
            Get-Text -Key 'premium.panel.opened' | Should Match 'Ввести код'
            Get-Text -Key 'premium.panel.notConfigured' | Should Match 'не налаштовано'
        }
        finally { Set-Language -Code 'en' }
        foreach ($code in 'en', 'uk') {
            (Get-Content -LiteralPath (Join-Path $script:RepoRoot "src\lang\$code.json") -Raw -Encoding UTF8 | ConvertFrom-Json).premium.panel.PSObject.Properties.Name -contains 'notWired' | Should Be $false
        }
    }
}

Describe 'Premium checkout: a test (sandbox) licence never opens PRO in a real build' {
    It 'allowed only where the build itself is set to sandbox' {
        Test-FreemiusEnvironmentAllowed -Config ([pscustomobject]@{ Environment = 'production' }) -LicenceEnvironment 'sandbox' | Should Be $false
        Test-FreemiusEnvironmentAllowed -Config ([pscustomobject]@{ Environment = 'sandbox' }) -LicenceEnvironment 'sandbox' | Should Be $true
        Test-FreemiusEnvironmentAllowed -Config ([pscustomobject]@{ Environment = 'production' }) -LicenceEnvironment 'production' | Should Be $true
    }
    It 'activation and check in production: a sandbox licence is refused (kind sandbox), with words for it' {
        $file = New-CheckoutConfig
        $send = {
            param([string]$Method, [string]$Url, [string]$Json, [string]$Token)
            if ($Url -match 'activate\.json') { return @{ Status = 200; Content = '{"install_id":5,"install_api_token":"t"}' } }
            @{ Status = 200; Content = '{"is_cancelled":false,"expiration":null,"environment":1}' }
        }
        (Invoke-FreemiusActivation -ConfigPath $file -Uid ('b' * 32) -LicenseKey 'A1B2-C3D4-E5F6-G7H8-J9K0' -Send $send).Error.Kind | Should Be 'sandbox'
        (Invoke-FreemiusCheck -ConfigPath $file -Uid ('b' * 32) -InstallId '5' -InstallApiToken 't' -LicenseKey 'A1B2-C3D4-E5F6-G7H8-J9K0' -Send $send).Error.Kind | Should Be 'sandbox'
        $sandbox = New-CheckoutConfig -Local @{ environment = 'sandbox'; sandboxToken = $script:Token; sandboxTimestamp = '1764670000' }
        (Invoke-FreemiusCheck -ConfigPath $sandbox -Uid ('b' * 32) -InstallId '5' -InstallApiToken 't' -LicenseKey 'A1B2-C3D4-E5F6-G7H8-J9K0' -Send $send).Ok | Should Be $true
        Get-PremiumErrorText -ErrorInfo @{ Kind = 'sandbox' } | Should Match 'test \(sandbox\) code'
    }
}

Describe 'Premium checkout: the owner''s sandbox token (tools\New-FreemiusSandboxToken.ps1)' {
    $tool = Join-Path $script:RepoRoot 'tools\New-FreemiusSandboxToken.ps1'
    It 'md5 of timestamp + product id + secret + public key + "checkout", as Freemius'' sample - 32 hex' {
        if (-not (Test-Path -LiteralPath $tool)) { Set-TestInconclusive -Message 'no tools\ in this edition'; return }
        . $tool
        $token = Get-FreemiusSandboxToken -Timestamp '1764670000' -ProductId '46355' -SecretKey 'SECRET-VALUE' -PublicKey 'PUBLIC-VALUE'
        $md5 = [Security.Cryptography.MD5]::Create()
        $expected = -join ($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes('176467000046355SECRET-VALUEPUBLIC-VALUEcheckout')) | ForEach-Object { $_.ToString('x2') })
        $token | Should Be $expected
        $token | Should Match '^[0-9a-f]{32}$'
        Get-FreemiusUnixTime -Now ([datetime]::new(2026, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)) | Should Be '1767225600'
    }
    It 'the Secret Key is asked for (not shown) and never written anywhere; the tool is never in a release' {
        if (-not (Test-Path -LiteralPath $tool)) { Set-TestInconclusive -Message 'no tools\ in this edition'; return }
        $text = Get-Content -LiteralPath $tool -Raw
        $text | Should Match 'Read-Host -AsSecureString'
        $text | Should Match 'ZeroFreeBSTR'
        $text | Should Not Match '(?i)Set-Content|Out-File|Add-Content|WriteAllText|Write-Log|Export-Clixml'
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Export-Public.ps1') -Raw) | Should Match 'assets\\, logs\\, reports\\ and src\\\.'      # what a release holds: no tools\
    }
    It 'the app never computes a sandbox token itself (it has no secret to make one with)' {
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src') -Recurse -File -Include *.ps1) {
            Get-Content -LiteralPath $file.FullName -Raw | Should Not Match 'Get-FreemiusSandboxToken'
        }
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src\premium') -File -Filter *.ps1) {
            Get-Content -LiteralPath $file.FullName -Raw | Should Not Match 'MD5'
        }
    }
}
