<#
    The Premium licence on this PC (1.2, step 4a): the activation kept locally, its state, the checks, and the
    activation from the "Enter code" dialog (src\ui\PremiumActivateDialog.xaml). The calls themselves: Freemius.ps1.

      Kept      %LOCALAPPDATA%\PCScanner\premium-licence.dat - uuid, install_id, install_api_token, license_key, plan, expiration,
                activated, last_check, last_ok, cancelled - never as plain text: protected with Windows' own DPAPI for
                this signed-in user (the guardian runs as that user and reads it too; another account cannot).
      One PC    one key, one activation: the same key again on this PC uses the kept activation (a check instead), so
                Freemius' quota is never spent twice.
      State     active    the last check said yes, at most 7 days ago (or it was just activated)
                grace     the last check could not reach Freemius - PRO goes on, trusting the last good check, for 7 days
                lapsed    no good check for more than 7 days: no subscription until one succeeds
                expired / cancelled   Freemius said so
                none      nothing kept
      Checks    at the start of PC Scanner, then once a day (an hourly look whether a day has passed). In the background:
                the window never waits for the network.
    PRO is open where the state is active or grace (setup\ProUnlock.ps1, after the owner's key and the demo switch,
    which keep working). Payment itself (the payment page) is the next step: not here.
#>

$script:PremiumStorePath = [IO.Path]::Combine([Environment]::GetFolderPath('LocalApplicationData'), 'PCScanner', 'premium-licence.dat')
$script:PremiumConfigPath = [IO.Path]::Combine((Split-Path -Parent $PSScriptRoot), 'config', 'freemius.json')
$script:PremiumGraceDays = 7
$script:PremiumCheckHours = 24
$script:PremiumStoreEntropy = [Text.Encoding]::UTF8.GetBytes('pcscanner:premium:v1')

# ============================================================================
#  Kept on this PC
# ============================================================================
function Protect-PremiumText {
    param([Parameter(Mandatory)][string]$Text)
    Add-Type -AssemblyName System.Security
    [Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($Text), $script:PremiumStoreEntropy,
            [Security.Cryptography.DataProtectionScope]::CurrentUser))
}

function Unprotect-PremiumText {
    param([Parameter(Mandatory)][string]$Text)
    Add-Type -AssemblyName System.Security
    [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($Text.Trim()), $script:PremiumStoreEntropy,
            [Security.Cryptography.DataProtectionScope]::CurrentUser))
}

# The kept activation, or $null (none, or it cannot be read - then it counts as none, and that is logged by the caller).
function Read-PremiumActivation {
    param([string]$Path = $script:PremiumStorePath)
    if (-not [IO.File]::Exists($Path)) { return $null }
    try {
        $json = Unprotect-PremiumText -Text ([IO.File]::ReadAllText($Path)) | ConvertFrom-Json
        if (-not $json.install_id -or -not $json.license_key) { return $null }
        $json
    }
    catch { $null }
}

function Save-PremiumActivation {
    param([Parameter(Mandatory)]$Activation, [string]$Path = $script:PremiumStorePath)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, (Protect-PremiumText -Text ($Activation | ConvertTo-Json -Compress)), (New-Object Text.UTF8Encoding $false))
}

function Remove-PremiumActivation {
    param([string]$Path = $script:PremiumStorePath)
    if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
}

# Times are kept as UTC text "yyyy-MM-ddTHH:mm:ssZ"; $null stays $null. Pure.
function ConvertTo-PremiumTime {
    param($Value)
    if ($null -eq $Value -or [string]$Value -eq '') { return $null }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture) }
    [string]$Value
}

function ConvertFrom-PremiumTime {
    param($Value)
    if ($null -eq $Value -or [string]$Value -eq '') { return $null }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture,
            ([Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal), [ref]$parsed)) { return $parsed }
    $null
}

# A new kept activation from a good activation (Invoke-FreemiusActivation's answer). Pure.
function New-PremiumActivation {
    param([Parameter(Mandatory)]$Answer, [Parameter(Mandatory)][string]$Uid, [Parameter(Mandatory)][string]$LicenseKey, [datetime]$Now = [datetime]::UtcNow)
    [pscustomobject]@{
        uuid = $Uid; install_id = [string]$Answer.InstallId; install_api_token = [string]$Answer.InstallApiToken; license_key = $LicenseKey.Trim()
        plan = [string]$Answer.Plan; expiration = (ConvertTo-PremiumTime $Answer.Expiration); cancelled = [bool]$Answer.Cancelled
        activated = (ConvertTo-PremiumTime $Now); last_check = (ConvertTo-PremiumTime $Now); last_ok = (ConvertTo-PremiumTime $Now)
    }
}

# ============================================================================
#  The state (pure)
# ============================================================================
function Get-PremiumLicenseState {
    param($Activation, [datetime]$Now = [datetime]::UtcNow, [int]$GraceDays = $script:PremiumGraceDays)
    $none = [pscustomobject]@{ State = 'none'; Unlocked = $false; Expiration = $null; GraceUntil = $null }
    if (-not $Activation) { return $none }
    $now = $Now.ToUniversalTime()
    $expiration = ConvertFrom-PremiumTime $Activation.expiration
    $lastOk = ConvertFrom-PremiumTime $Activation.last_ok
    $lastCheck = ConvertFrom-PremiumTime $Activation.last_check
    $state = if ($Activation.cancelled) { 'cancelled' }
    elseif ($expiration -and $expiration -lt $now) { 'expired' }
    elseif (-not $lastOk -or ($now - $lastOk).TotalDays -gt $GraceDays) { 'lapsed' }
    elseif ($lastCheck -and $lastCheck -gt $lastOk) { 'grace' }
    else { 'active' }
    [pscustomobject]@{
        State = $state; Unlocked = [bool]($state -in 'active', 'grace'); Expiration = $expiration
        GraceUntil = $(if ($state -eq 'grace') { $lastOk.AddDays($GraceDays) } else { $null })
    }
}

# Is a check due? At the start (-Force), else when the last one is a day old. Pure.
function Test-PremiumCheckDue {
    param($Activation, [datetime]$Now = [datetime]::UtcNow, [switch]$Force, [int]$Hours = $script:PremiumCheckHours)
    if (-not $Activation) { return $false }
    if ($Force) { return $true }
    $lastCheck = ConvertFrom-PremiumTime $Activation.last_check
    (-not $lastCheck) -or (($Now.ToUniversalTime() - $lastCheck).TotalHours -ge $Hours)
}

# A check's answer folded into the kept activation. Pure: returns the new one.
#   Ok                        last_ok and last_check now; its end date and "cancelled" as Freemius says
#   no network / other error  last_check only: the grace counts from the last good check
#   invalid / expired / cancelled   Freemius says the licence is gone: cancelled
function Update-PremiumActivationFromCheck {
    param([Parameter(Mandatory)]$Activation, [Parameter(Mandatory)]$Answer, [datetime]$Now = [datetime]::UtcNow)
    $next = $Activation | Select-Object *
    $next.last_check = ConvertTo-PremiumTime $Now
    if ($Answer.Ok) {
        $next.last_ok = ConvertTo-PremiumTime $Now
        $next.cancelled = [bool]$Answer.Cancelled
        $next.expiration = ConvertTo-PremiumTime $Answer.Expiration
    }
    elseif ($Answer.Error -and $Answer.Error.Kind -in 'invalid', 'expired', 'cancelled') { $next.cancelled = $true }
    $next
}

# What the PRO lock asks (setup\ProUnlock.ps1): the kept licence, as of now.
function Get-PremiumLicenseUnlock {
    param([string]$Path = $script:PremiumStorePath)
    $activation = Read-PremiumActivation -Path $Path
    $state = Get-PremiumLicenseState -Activation $activation
    [pscustomobject]@{ Unlocked = $state.Unlocked; State = $state.State; Activation = $activation; Expiration = $state.Expiration }
}

# ============================================================================
#  The app: activation, checks, the "Enter code" dialog
# ============================================================================
# A key as the person typed or pasted it - taken AS IS: Freemius' keys hold characters such as : = # % ; and may start
# with any prefix, so nothing is checked or "cleaned" by its form. Only the spaces at its two ends go. $null = nothing typed.
function ConvertTo-PremiumLicenseKey {
    param([string]$Text)
    $key = ([string]$Text).Trim()
    if (-not $key) { return $null }
    $key
}

<#
    What the dialog does with a key (pure):
      empty    nothing typed
      reuse    this key is the one kept for this PC: no new activation (Freemius' quota), a check instead
      activate a new activation
#>
function Get-PremiumActivationPlan {
    param([string]$LicenseKey, $Kept, [string]$Uid)
    if (-not $LicenseKey) { return 'empty' }
    if ($Kept -and [string]$Kept.license_key -ceq $LicenseKey -and [string]$Kept.uuid -eq $Uid) { return 'reuse' }
    'activate'
}

# The words for what went wrong (src\lang: premium.activate.error.<kind>).
function Get-PremiumErrorText {
    param($ErrorInfo)
    $kind = if ($ErrorInfo -and $ErrorInfo.Kind) { [string]$ErrorInfo.Kind } else { 'other' }
    if ($kind -notin 'empty', 'network', 'invalid', 'utilized', 'activated', 'expired', 'cancelled', 'config', 'sandbox') { $kind = 'other' }
    $message = if ($ErrorInfo -and $ErrorInfo.Message) { [string]$ErrorInfo.Message } else { '' }
    Get-Text -Key "premium.activate.error.$kind" -Arguments @{ message = $message }
}

# PRO's state is decided once per process (Test-ProUnlocked): after an activation or a check it is decided again, and
# what shows it follows - the Premium slot, the manage block's line, Guardian (started where PRO is now active).
function Update-PremiumAfterLicenceChange {
    $script:ProUnlock = $null
    [void](Test-ProUnlocked)
    Set-PremiumSubscriptionFromLicence
    Update-GuardianOffer
    if (Test-ProUnlocked) { [void](Invoke-GuardianAutoStart) }
    else { [void](Invoke-GuardianScheduleFollowPro -Unlocked $false) }      # PRO gone: its start with Windows removed
}

<#
    The manage block's subscription line from the kept licence (no licence, e.g. the owner key: none).
    Kind = what kind of subscription it is: 'trial' / 'renewing' / 'cancelled', or $null = not known. Always $null here:
    the licence answer the app can read with its install token (license.json) holds only expiration and is_cancelled -
    no trial flag, no payment method, no renewal (checked on a real trial licence; the install's subscription and
    payment endpoints answer 401 to that token). A trial without a card and a renewing paid subscription look the same
    there, so the line stays neutral ("Active until <date>") and never promises a renewal. is_cancelled is the licence
    itself cancelled (PRO closed), not "auto-renewal switched off".
#>
function Set-PremiumSubscriptionFromLicence {
    $licence = Get-PremiumLicenseUnlock
    $script:PremiumSubscription = if ($licence.Unlocked -and $licence.Activation) {
        @{ ActiveUntil = $(if ($licence.Expiration) { $licence.Expiration.ToLocalTime() } else { $null }); Price = $script:PremiumPrice; Licence = $true; Kind = $null }
    }
    else { $null }
}

# The check: at the start (-Force) and once a day. In the background; its answer is kept, then PRO is decided again.
function Invoke-PremiumLicenseCheck {
    param([switch]$Force)
    if ($script:PremiumCheckRunning) { return $false }
    $kept = Read-PremiumActivation
    if (-not (Test-PremiumCheckDue -Activation $kept -Force:$Force)) { return $false }
    $script:PremiumCheckRunning = $true
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FreemiusClient) -Command 'Invoke-FreemiusCheck' -Parameters @{
        ConfigPath = $script:PremiumConfigPath; Uid = [string]$kept.uuid; InstallId = [string]$kept.install_id
        InstallApiToken = [string]$kept.install_api_token; LicenseKey = [string]$kept.license_key
    }
    Start-UiTask -Job $job -OnDone 'Complete-PremiumLicenseCheck' -TimeoutMs 45000
    $true
}

function Complete-PremiumLicenseCheck {
    param($Output, [string]$ErrorText, [hashtable]$Context)
    $script:PremiumCheckRunning = $false
    $answer = @($Output | Where-Object { $_ -and $_.PSObject.Properties.Name -contains 'Ok' })[-1]
    if (-not $answer) { $answer = [pscustomobject]@{ Ok = $false; Error = [pscustomobject]@{ Kind = 'network'; Message = $ErrorText } } }
    $kept = Read-PremiumActivation
    if (-not $kept) { return }
    $next = Update-PremiumActivationFromCheck -Activation $kept -Answer $answer
    try { Save-PremiumActivation -Activation $next } catch { Write-Log -Level WARN -Message "Premium: the licence could not be kept: $($_.Exception.Message)" }
    $state = Get-PremiumLicenseState -Activation $next
    if ($answer.Ok) { Write-Log "Premium: the licence was checked - $($state.State)." }
    else { Write-Log -Level WARN -Message "Premium: the licence could not be checked ($($answer.Error.Kind): $($answer.Error.Message)) - $($state.State)." }
    Update-PremiumAfterLicenceChange
}

# The hourly look: a check only when a day has passed since the last one.
function Start-PremiumLicenseSchedule {
    if ($script:PremiumCheckTimer) { return }
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromHours(1)
    $timer.add_Tick({ Invoke-UiAction { [void](Invoke-PremiumLicenseCheck) } })
    $timer.Start()
    $script:PremiumCheckTimer = $timer
}

<#
    The "Enter code" dialog: filled but not shown (New-PremiumActivateDialog), so it can be checked without a click.
    Its states (Set-PremiumActivateState): empty / activating / done / error - the words in English and Ukrainian.
#>
function New-PremiumActivateDialog {
    param($Owner)
    $ui = Import-Xaml -Path $script:Paths.PremiumActivateXaml
    $ui.Root.Resources.MergedDictionaries.Add($script:UI.Root.Resources)      # styles + texts of the main window
    $ui.Root.Title = Get-Text -Key 'premium.activate.windowTitle'
    $image = Get-GuardianOfferBitmap
    if ($image) { $ui.PremiumActivateImage.Source = $image } else { $ui.PremiumActivateImage.Visibility = 'Collapsed' }
    $ui.PremiumKeyBox.Tag = $ui
    $ui.PremiumActivateButton.Tag = $ui
    $ui.PremiumKeyBox.add_TextChanged({ param($sender, $e) Invoke-UiAction { Update-PremiumActivateButton -UI $sender.Tag } })
    $ui.PremiumKeyBox.add_KeyDown({ param($sender, $e) if ($e.Key -eq 'Return' -and $sender.Tag.PremiumActivateButton.IsEnabled) { Invoke-UiAction { Start-PremiumActivation -UI $sender.Tag } } })
    $ui.PremiumActivateButton.add_Click({ param($sender, $e) Invoke-UiAction { Start-PremiumActivation -UI $sender.Tag } })
    $ui.PremiumActivateClose.add_Click({ param($sender, $e) [Windows.Window]::GetWindow($sender).Close() })
    Set-PremiumActivateState -UI $ui -State 'empty'
    $ui
}

# The dialog in one of its states. -Message: the error's words.
function Set-PremiumActivateState {
    param([Parameter(Mandatory)]$UI, [Parameter(Mandatory)][ValidateSet('empty', 'activating', 'done', 'error')][string]$State, [string]$Message)
    $UI.PremiumActivateState = $State
    $busy = $State -eq 'activating'
    $done = $State -eq 'done'
    $UI.PremiumKeyBox.IsEnabled = -not ($busy -or $done)
    $UI.PremiumActivateProgress.Visibility = if ($busy) { 'Visible' } else { 'Collapsed' }
    $UI.PremiumActivateButton.Visibility = if ($done) { 'Collapsed' } else { 'Visible' }
    $UI.PremiumActivateButtonText.Text = Get-Text -Key $(switch ($State) { 'activating' { 'premium.activate.activating' } 'error' { 'premium.activate.retry' } default { 'premium.activate.button' } })
    $UI.PremiumActivateDone.Visibility = if ($done) { 'Visible' } else { 'Collapsed' }
    $UI.PremiumActivateError.Visibility = if ($State -eq 'error') { 'Visible' } else { 'Collapsed' }
    $UI.PremiumActivateErrorText.Text = if ($State -eq 'error') { $Message } else { '' }
    $UI.PremiumActivateHint.Visibility = if ($State -in 'empty', 'activating') { 'Visible' } else { 'Collapsed' }
    $UI.PremiumActivateCloseText.Text = Get-Text -Key $(if ($done) { 'premium.activate.finish' } else { 'premium.close' })
    Update-PremiumActivateButton -UI $UI
}

# "Activate" only with something typed, and not while it runs.
function Update-PremiumActivateButton {
    param([Parameter(Mandatory)]$UI)
    $UI.PremiumActivateButton.IsEnabled = [bool]((ConvertTo-PremiumLicenseKey -Text $UI.PremiumKeyBox.Text) -and $UI.PremiumActivateState -in 'empty', 'error')
}

# "Activate": the key, then - in the background - Freemius. A key already kept for this PC is not activated again.
function Start-PremiumActivation {
    param([Parameter(Mandatory)]$UI)
    $key = ConvertTo-PremiumLicenseKey -Text $UI.PremiumKeyBox.Text
    $uid = Get-FreemiusUid
    $plan = Get-PremiumActivationPlan -LicenseKey $key -Kept (Read-PremiumActivation) -Uid $uid
    if ($plan -eq 'empty') { Set-PremiumActivateState -UI $UI -State 'error' -Message (Get-PremiumErrorText -ErrorInfo @{ Kind = 'empty' }); return }
    Set-PremiumActivateState -UI $UI -State 'activating'
    if ($plan -eq 'reuse') {
        Write-Log 'Premium: this key is already kept for this PC - no new activation, a check instead.'
        $kept = Read-PremiumActivation
        $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FreemiusClient) -Command 'Invoke-FreemiusCheck' -Parameters @{
            ConfigPath = $script:PremiumConfigPath; Uid = $uid; InstallId = [string]$kept.install_id; InstallApiToken = [string]$kept.install_api_token; LicenseKey = $key
        }
        Start-UiTask -Job $job -OnDone 'Complete-PremiumReuse' -Context @{ UI = $UI } -TimeoutMs 45000
        return
    }
    Write-Log 'Premium: activating a key on this PC.'
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FreemiusClient) -Command 'Invoke-FreemiusActivation' -Parameters @{
        ConfigPath = $script:PremiumConfigPath; Uid = $uid; LicenseKey = $key; Title = [Environment]::MachineName; Version = $script:AppVersion
    }
    Start-UiTask -Job $job -OnDone 'Complete-PremiumActivation' -Context @{ UI = $UI; Uid = $uid; Key = $key } -TimeoutMs 45000
}

function Complete-PremiumActivation {
    param($Output, [string]$ErrorText, [hashtable]$Context)
    $answer = @($Output | Where-Object { $_ -and $_.PSObject.Properties.Name -contains 'Ok' })[-1]
    if (-not $answer) { $answer = [pscustomobject]@{ Ok = $false; Error = [pscustomobject]@{ Kind = 'network'; Message = $ErrorText } } }
    if (-not $answer.Ok) {
        Write-Log -Level WARN -Message "Premium: activation failed ($($answer.Error.Kind): $($answer.Error.Message))."
        Set-PremiumActivateState -UI $Context.UI -State 'error' -Message (Get-PremiumErrorText -ErrorInfo $answer.Error)
        return
    }
    $activation = New-PremiumActivation -Answer $answer -Uid $Context.Uid -LicenseKey $Context.Key
    try { Save-PremiumActivation -Activation $activation }
    catch { Write-Log -Level WARN -Message "Premium: activated, but it could not be kept on this PC: $($_.Exception.Message)" }
    Write-Log ("Premium: activated on this PC (install {0}, plan '{1}')." -f $activation.install_id, $activation.plan)
    Set-PremiumActivateState -UI $Context.UI -State 'done'
    Update-PremiumAfterLicenceChange
    Start-GuardianScheduleAuto -Trigger activation -DelayMs 700      # once: Guardian 24/7 with Windows, one UAC
}

function Complete-PremiumReuse {
    param($Output, [string]$ErrorText, [hashtable]$Context)
    $answer = @($Output | Where-Object { $_ -and $_.PSObject.Properties.Name -contains 'Ok' })[-1]
    if (-not $answer) { $answer = [pscustomobject]@{ Ok = $false; Error = [pscustomobject]@{ Kind = 'network'; Message = $ErrorText } } }
    $kept = Read-PremiumActivation
    if ($kept) {
        $next = Update-PremiumActivationFromCheck -Activation $kept -Answer $answer
        try { Save-PremiumActivation -Activation $next } catch { }
        $state = Get-PremiumLicenseState -Activation $next
    }
    else { $state = Get-PremiumLicenseState -Activation $null }
    if ($state.Unlocked) {
        Set-PremiumActivateState -UI $Context.UI -State 'done'
        Start-GuardianScheduleAuto -Trigger activation -DelayMs 700
    }
    else {
        $errorInfo = if ($answer.Ok) { @{ Kind = $(if ($state.State -eq 'expired') { 'expired' } else { 'cancelled' }) } } else { $answer.Error }
        Set-PremiumActivateState -UI $Context.UI -State 'error' -Message (Get-PremiumErrorText -ErrorInfo $errorInfo)
    }
    Update-PremiumAfterLicenceChange
}

function Show-PremiumActivateDialog {
    param($Owner)
    $ui = New-PremiumActivateDialog
    if ($Owner -and $Owner.IsVisible) { $ui.Root.Owner = $Owner }
    elseif ($script:UI.Root.IsVisible) { $ui.Root.Owner = $script:UI.Root }
    else { $ui.Root.WindowStartupLocation = 'CenterScreen' }
    if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $ui.Root }
    Write-Log 'Premium: the "Enter code" dialog was opened.'
    $script:PremiumActivateDialog = $ui
    try { [void]$ui.Root.ShowDialog() } finally { $script:PremiumActivateDialog = $null }
}
