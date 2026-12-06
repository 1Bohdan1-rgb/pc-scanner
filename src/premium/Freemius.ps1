<#
    Freemius licence activation for an app (1.2, step 4a), after Freemius' own flow "Integrating License Key Activation"
    (freemius.com/help/documentation/saas/integrating-license-key-activation):
      activate   POST {api}/products/{product_id}/licenses/activate.json            JSON body: uid, license_key, title,
                 version. No Authorization header. Answers install_id, install_api_token, license_plan_name, ...
      check      GET  {api}/products/{product_id}/installs/{install_id}/license.json?uid=...&license_key=...
                 (the install's own token as Bearer). Answers is_cancelled and expiration ("Y-m-d H:i:s", null = lifetime).
      deactivate POST {api}/products/{product_id}/licenses/deactivate.json          JSON body: uid, install_id, license_key.
    Only the product's id goes into a request; the public key is kept in the config but used by none of these calls; the
    secret key is never used, read or stored here. The config (src\config\freemius.json) holds the product's real values;
    a value that is a placeholder counts as not set, and then nothing is sent ("not configured").
    Self-contained on purpose (no function of the app): it also runs in a background runspace (Start-BackgroundJob).
    Every request goes through -Send (a script block): the tests give a stand-in, nothing goes over the network there.
    Never throws: every answer is an object with Ok and, when not Ok, an Error { Kind; Code; Message; Http }.
#>

$script:FreemiusUidPrefix = 'pcscanner:'
$script:FreemiusPlaceholder = '^(|.*PLACEHOLDER.*|<.*>)$'

# ============================================================================
#  The device (pure + one registry read)
# ============================================================================
# Freemius' uid: exactly 32 characters, the same for this PC at every start. SHA-256 of "pcscanner:" + the machine id,
# the first 32 hex characters, lower case. Pure.
function ConvertTo-FreemiusUid {
    param([Parameter(Mandatory)][string]$MachineId)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($script:FreemiusUidPrefix + $MachineId.Trim().ToLowerInvariant())) }
    finally { $sha.Dispose() }
    (-join ($hash | ForEach-Object { $_.ToString('x2') })).Substring(0, 32)
}

# The machine id: Windows' own MachineGuid (unique per Windows installation, survives a rename). The PC's name only when
# it cannot be read (then the uid changes with a rename - logged by the caller).
function Get-FreemiusMachineId {
    try {
        $key = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
        try {
            $crypto = $key.OpenSubKey('SOFTWARE\Microsoft\Cryptography')
            if ($crypto) { try { $guid = [string]$crypto.GetValue('MachineGuid') } finally { $crypto.Dispose() } }
        }
        finally { $key.Dispose() }
        if ($guid) { return [pscustomobject]@{ Id = $guid; Source = 'MachineGuid' } }
    }
    catch { }
    [pscustomobject]@{ Id = [Environment]::MachineName; Source = 'ComputerName' }
}

function Get-FreemiusUid { ConvertTo-FreemiusUid -MachineId (Get-FreemiusMachineId).Id }

# ============================================================================
#  The config
# ============================================================================
# src\config\freemius.json: productId, planId, publicKey, checkoutTrial (+ checkoutTrialSpare), environment, apiBase; the owner's
# freemius.local.json next to it (gitignored, never released) may switch to sandbox with its token and time - nothing else.
# A key that is missing, or a placeholder, counts as not set. A "secret" anything in either is refused.
function Read-FreemiusConfig {
    param([Parameter(Mandatory)][string]$Path, [string]$LocalPath = [IO.Path]::Combine([IO.Path]::GetDirectoryName($Path), 'freemius.local.json'))
    $config = [pscustomobject]@{ ProductId = ''; PublicKey = ''; PlanId = ''; CheckoutTrial = 'free'; CheckoutTrialSpare = 'paid'; SandboxToken = ''; SandboxTimestamp = ''
        Environment = 'production'; ApiBase = 'https://api.freemius.com/v1'; CheckoutBase = 'https://checkout.freemius.com'; Local = $false; Problems = @() }
    try { $json = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { $config.Problems = @("the config could not be read: $($_.Exception.Message)"); return $config }
    foreach ($name in @($json.PSObject.Properties.Name)) {
        if ($name -match '(?i)secret') { $config.Problems += "a secret ('$name') must never be in the app's config - it is ignored" }
    }
    $value = { param($Node) $text = ([string]$Node).Trim(); if ($text -and $text -notmatch $script:FreemiusPlaceholder) { $text } else { '' } }
    $config.ProductId = & $value $json.productId
    $config.PlanId = & $value $json.planId
    $config.PublicKey = & $value $json.publicKey
    if ($json.checkoutTrial -in 'free', 'paid', 'true', 'false') { $config.CheckoutTrial = [string]$json.checkoutTrial }
    if ($json.checkoutTrialSpare -in 'free', 'paid', 'true', 'false') { $config.CheckoutTrialSpare = [string]$json.checkoutTrialSpare }
    if ($json.environment -in 'production', 'sandbox') { $config.Environment = [string]$json.environment }
    if ($json.apiBase -and [string]$json.apiBase -match '^https://') { $config.ApiBase = ([string]$json.apiBase).TrimEnd('/') }
    # the owner's local override (gitignored, never released): only the sandbox - its token, its time, the switch
    if ($LocalPath -and [IO.File]::Exists($LocalPath)) {
        try {
            $local = Get-Content -LiteralPath $LocalPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($name in @($local.PSObject.Properties.Name)) {
                if ($name -match '(?i)secret') { $config.Problems += "a secret ('$name') must never be in the local config either - it is ignored" }
            }
            if ($local.environment -in 'production', 'sandbox') { $config.Environment = [string]$local.environment }
            $config.SandboxToken = & $value $local.sandboxToken
            $config.SandboxTimestamp = & $value $local.sandboxTimestamp
            $config.Local = $true
        }
        catch { $config.Problems += "the local config could not be read: $($_.Exception.Message)" }
    }
    $config
}

# Configured = a real product id (digits). The public key is not used by these calls.
function Test-FreemiusConfigured {
    param($Config)
    [bool]($Config -and $Config.ProductId -notmatch $script:FreemiusPlaceholder -and $Config.ProductId -match '^\d+$')
}

# ============================================================================
#  Requests
# ============================================================================
# What went wrong, in a few kinds the app has words for. Freemius' error body: {"error": {"type", "message", "code",
# "http"}}. Pure.
#   network      no answer (no internet, DNS, timeout)        invalid      no such key
#   utilized     the key's quota is used (another PC has it)  activated    already active on this install
#   expired      the licence has ended                        cancelled    cancelled by the seller
#   config       the product is not configured in this build  other        anything else (its message is kept)
function ConvertFrom-FreemiusError {
    param($Body, [int]$Http, [string]$Fallback)
    $code = ''; $message = $Fallback
    if ($Body -and $Body.error) {
        $code = [string]$Body.error.code
        if ($Body.error.message) { $message = [string]$Body.error.message }
        if (-not $Http -and $Body.error.http) { $Http = [int]$Body.error.http }
    }
    $kind = switch -Regex ($code) {
        '^license_utilized$' { 'utilized'; break }
        '^license_activated$' { 'activated'; break }
        '^license_expired$' { 'expired'; break }
        '^license_cancel' { 'cancelled'; break }
        '^(invalid_license_key|license_not_found|not_found)$' { 'invalid'; break }
        default {
            if ($Http -eq 404) { 'invalid' } elseif ($message -match '(?i)quota|utiliz') { 'utilized' } elseif ($message -match '(?i)expired') { 'expired' } else { 'other' }
        }
    }
    [pscustomobject]@{ Kind = $kind; Code = $code; Message = $message; Http = $Http }
}

<#
    One request: -Method, -Url, -Body (a hashtable, sent as JSON), -Token (Bearer). Returns @{ Ok; Data; Error }.
    -Send is what really goes over the network (Invoke-WebRequest, TLS 1.2, 20 s); the tests give a stand-in that
    returns @{ Status; Content } or throws like it would.
#>
$script:FreemiusSend = {
    param([string]$Method, [string]$Url, [string]$Json, [string]$Token)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $headers = @{ Accept = 'application/json' }
    if ($Token) { $headers.Authorization = "Bearer $Token" }
    $call = @{ Method = $Method; Uri = $Url; Headers = $headers; UseBasicParsing = $true; TimeoutSec = 20; ErrorAction = 'Stop' }
    if ($Json) { $call.Body = [Text.Encoding]::UTF8.GetBytes($Json); $call.ContentType = 'application/json; charset=utf-8' }
    try {
        $answer = Invoke-WebRequest @call
        @{ Status = [int]$answer.StatusCode; Content = [string]$answer.Content }
    }
    catch [System.Net.WebException] {
        $response = $_.Exception.Response
        if (-not $response) { throw }      # no answer at all: the network
        $reader = New-Object IO.StreamReader($response.GetResponseStream())
        try { @{ Status = [int]$response.StatusCode; Content = $reader.ReadToEnd() } } finally { $reader.Dispose() }
    }
}

function Invoke-FreemiusRequest {
    param([Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][string]$Url, [hashtable]$Body, [string]$Token, [scriptblock]$Send = $script:FreemiusSend)
    $json = if ($Body) { $Body | ConvertTo-Json -Compress } else { $null }
    try { $answer = & $Send $Method $Url $json $Token }
    catch { return [pscustomobject]@{ Ok = $false; Data = $null; Error = [pscustomobject]@{ Kind = 'network'; Code = ''; Message = $_.Exception.Message; Http = 0 } } }
    $data = $null
    try { if ($answer.Content) { $data = $answer.Content | ConvertFrom-Json } } catch { }
    if ([int]$answer.Status -ge 200 -and [int]$answer.Status -lt 300 -and -not ($data -and $data.error)) {
        return [pscustomobject]@{ Ok = $true; Data = $data; Error = $null }
    }
    [pscustomobject]@{ Ok = $false; Data = $data; Error = (ConvertFrom-FreemiusError -Body $data -Http ([int]$answer.Status) -Fallback "HTTP $($answer.Status)") }
}

function New-FreemiusConfigError {
    [pscustomobject]@{ Ok = $false; Error = [pscustomobject]@{ Kind = 'config'; Code = ''; Message = 'Freemius is not configured in this build (src\config\freemius.json)'; Http = 0 } }
}

# ============================================================================
#  The three calls
# ============================================================================
# Activates -LicenseKey on this PC (-Uid), named -Title (the PC's name). Ok: InstallId, InstallApiToken, Plan.
function Invoke-FreemiusActivate {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Uid, [Parameter(Mandatory)][string]$LicenseKey,
        [string]$Title = [Environment]::MachineName, [string]$Version, [scriptblock]$Send = $script:FreemiusSend)
    if (-not (Test-FreemiusConfigured -Config $Config)) { return New-FreemiusConfigError }
    $body = @{ uid = $Uid; license_key = $LicenseKey.Trim(); title = $Title }
    if ($Version) { $body.version = $Version }
    $answer = Invoke-FreemiusRequest -Method POST -Url ('{0}/products/{1}/licenses/activate.json' -f $Config.ApiBase, $Config.ProductId) -Body $body -Send $Send
    if (-not $answer.Ok) { return [pscustomobject]@{ Ok = $false; Error = $answer.Error } }
    $d = $answer.Data
    if (-not $d.install_id -or -not $d.install_api_token) {
        return [pscustomobject]@{ Ok = $false; Error = [pscustomobject]@{ Kind = 'other'; Code = ''; Message = 'the answer had no install_id / install_api_token'; Http = 200 } }
    }
    [pscustomobject]@{ Ok = $true; InstallId = [string]$d.install_id; InstallApiToken = [string]$d.install_api_token
        Plan = [string]$d.license_plan_name; PlanId = [string]$d.license_plan_id; Error = $null }
}

# Reads the licence of this install. Ok: Cancelled, Expiration ([datetime] UTC, $null = lifetime), Environment.
function Test-FreemiusLicense {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Uid, [Parameter(Mandatory)][string]$InstallId,
        [Parameter(Mandatory)][string]$InstallApiToken, [Parameter(Mandatory)][string]$LicenseKey, [scriptblock]$Send = $script:FreemiusSend)
    if (-not (Test-FreemiusConfigured -Config $Config)) { return New-FreemiusConfigError }
    $url = '{0}/products/{1}/installs/{2}/license.json?uid={3}&license_key={4}' -f $Config.ApiBase, $Config.ProductId, [Uri]::EscapeDataString($InstallId),
        [Uri]::EscapeDataString($Uid), [Uri]::EscapeDataString($LicenseKey)
    $answer = Invoke-FreemiusRequest -Method GET -Url $url -Token $InstallApiToken -Send $Send
    if (-not $answer.Ok) { return [pscustomobject]@{ Ok = $false; Error = $answer.Error } }
    $d = $answer.Data
    $expiration = $null
    if ($d.expiration) {
        $parsed = [datetime]::MinValue
        if ([datetime]::TryParseExact([string]$d.expiration, 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture,
                ([Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal), [ref]$parsed)) { $expiration = $parsed }
    }
    [pscustomobject]@{ Ok = $true; Cancelled = [bool]$d.is_cancelled; Expiration = $expiration
        Environment = $(if ([string]$d.environment -eq '1') { 'sandbox' } else { 'production' }); Error = $null }
}

# Frees this PC's activation of the key (so it can be activated on another PC).
function Invoke-FreemiusDeactivate {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Uid, [Parameter(Mandatory)][string]$InstallId,
        [Parameter(Mandatory)][string]$LicenseKey, [string]$InstallApiToken, [scriptblock]$Send = $script:FreemiusSend)
    if (-not (Test-FreemiusConfigured -Config $Config)) { return New-FreemiusConfigError }
    $body = @{ uid = $Uid; install_id = $InstallId; license_key = $LicenseKey }
    $answer = Invoke-FreemiusRequest -Method POST -Url ('{0}/products/{1}/licenses/deactivate.json' -f $Config.ApiBase, $Config.ProductId) -Body $body -Token $InstallApiToken -Send $Send
    if (-not $answer.Ok) { return [pscustomobject]@{ Ok = $false; Error = $answer.Error } }
    [pscustomobject]@{ Ok = $true; Error = $null }
}

<#
    The whole activation as the background job runs it (Start-BackgroundJob -Command Invoke-FreemiusActivation): activate,
    then read the licence once for its end date. A check that fails right after a good activation does not undo it:
    the activation counts, its end date is read again at the next check.
#>
function Invoke-FreemiusActivation {
    param([Parameter(Mandatory)][string]$ConfigPath, [Parameter(Mandatory)][string]$Uid, [Parameter(Mandatory)][string]$LicenseKey,
        [string]$Title = [Environment]::MachineName, [string]$Version, [scriptblock]$Send = $script:FreemiusSend)
    $config = Read-FreemiusConfig -Path $ConfigPath
    $activated = Invoke-FreemiusActivate -Config $config -Uid $Uid -LicenseKey $LicenseKey -Title $Title -Version $Version -Send $Send
    if (-not $activated.Ok) { return $activated }
    $check = Test-FreemiusLicense -Config $config -Uid $Uid -InstallId $activated.InstallId -InstallApiToken $activated.InstallApiToken -LicenseKey $LicenseKey -Send $Send
    if ($check.Ok -and -not (Test-FreemiusEnvironmentAllowed -Config $config -LicenceEnvironment $check.Environment)) { return New-FreemiusSandboxError }
    $activated | Add-Member -NotePropertyName Checked -NotePropertyValue ([bool]$check.Ok)
    $activated | Add-Member -NotePropertyName Cancelled -NotePropertyValue $(if ($check.Ok) { $check.Cancelled } else { $false })
    $activated | Add-Member -NotePropertyName Expiration -NotePropertyValue $(if ($check.Ok) { $check.Expiration } else { $null })
    $activated
}

# The check as the background job runs it (once at start, then once a day).
function Invoke-FreemiusCheck {
    param([Parameter(Mandatory)][string]$ConfigPath, [Parameter(Mandatory)][string]$Uid, [Parameter(Mandatory)][string]$InstallId,
        [Parameter(Mandatory)][string]$InstallApiToken, [Parameter(Mandatory)][string]$LicenseKey, [scriptblock]$Send = $script:FreemiusSend)
    $config = Read-FreemiusConfig -Path $ConfigPath
    $check = Test-FreemiusLicense -Config $config -Uid $Uid -InstallId $InstallId -InstallApiToken $InstallApiToken -LicenseKey $LicenseKey -Send $Send
    if ($check.Ok -and -not (Test-FreemiusEnvironmentAllowed -Config $config -LicenceEnvironment $check.Environment)) { return New-FreemiusSandboxError }
    $check
}

# ============================================================================
#  Test licences in a real build: never
# ============================================================================
# A sandbox (test) licence opens PRO only where the build itself is set to sandbox: a test token that leaked into a
# release must never give PRO for free. Pure.
function Test-FreemiusEnvironmentAllowed {
    param($Config, [string]$LicenceEnvironment)
    -not ($LicenceEnvironment -eq 'sandbox' -and $Config.Environment -ne 'sandbox')
}

function New-FreemiusSandboxError {
    [pscustomobject]@{ Ok = $false; Error = [pscustomobject]@{ Kind = 'sandbox'; Code = ''; Message = 'a sandbox (test) licence in a production build'; Http = 0 } }
}

# ============================================================================
#  The payment page (Freemius' hosted checkout, step 4b)
# ============================================================================
<#
    "Try 7 days free" opens Freemius' own secure page in the default browser - PC Scanner sees no card, no payment, no
    personal data. After it, the activation code arrives by e-mail and is entered in "Enter code" (License.ps1).
      https://checkout.freemius.com/app/{productId}/plan/{planId}/?trial={checkoutTrial}
    trial=free: the trial without a payment method (the plan's own length - 7 days); checkoutTrialSpare (paid) is kept in
    the config for later, the button never uses it. Nothing else goes into the link.
    sandbox: + sandbox={sandboxToken}&s_ctx_ts={sandboxTimestamp}, only from the owner's local override
    (freemius.local.json, gitignored, never released): Freemius makes that token from the SECRET key, which the app must
    never have (tools\New-FreemiusSandboxToken.ps1 makes it on the owner's PC). In production never added.
    $null = not configured: nothing is opened, the panel says so.
#>
function Test-FreemiusCheckoutConfigured {
    param($Config)
    if (-not $Config -or $Config.ProductId -notmatch '^\d+$' -or $Config.PlanId -notmatch '^\d+$') { return $false }
    if ($Config.Environment -eq 'sandbox') { return [bool]($Config.SandboxToken -match '^[0-9a-f]{32}$' -and $Config.SandboxTimestamp -match '^\d+$') }
    $true
}

function Get-FreemiusCheckoutUrl {
    param([Parameter(Mandatory)]$Config, [ValidateSet('', 'free', 'paid', 'true', 'false')][string]$Trial = '')
    if (-not (Test-FreemiusCheckoutConfigured -Config $Config)) { return $null }
    $query = [ordered]@{ trial = $(if ($Trial) { $Trial } else { $Config.CheckoutTrial }) }
    if ($Config.Environment -eq 'sandbox') { $query.sandbox = $Config.SandboxToken; $query.s_ctx_ts = $Config.SandboxTimestamp }
    $pairs = foreach ($name in $query.Keys) { '{0}={1}' -f $name, [Uri]::EscapeDataString([string]$query[$name]) }
    '{0}/app/{1}/plan/{2}/?{3}' -f $Config.CheckoutBase, $Config.ProductId, $Config.PlanId, ($pairs -join '&')
}

# The customer's own Freemius account (subscription, invoices, cancelling): its login page, by e-mail. Nothing of
# this PC or of the licence goes into the link. Pure.
function Get-FreemiusPortalUrl { 'https://users.freemius.com/login' }

# Only Freemius' own checkout over https is ever opened. Pure.
function Test-FreemiusCheckoutUrl {
    param([string]$Url)
    [bool]($Url -and $Url -match '^https://checkout\.freemius\.com/app/\d+/plan/\d+/\?')
}
