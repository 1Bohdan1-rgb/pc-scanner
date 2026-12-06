<#
    The PRO lock (Guardian and the three driver installs, $script:GuardianOfferFixIds) and the owner's way to open it on his own PCs, until the paid
    licence exists (roadmap item 4). Without an unlock everything PRO stays locked: the driver installs show their
    "PRO - Guardian" tag and open the Guardian information panel instead of running; the guardian does not run.

    Unlocked by ONE of:
      1. a key file "owner-unlock.ps1", next to the app (portable: the app folder; installed: %ProgramData%\PCScanner),
         that is ONLY comment lines starting with the marker line below, and carries a VALID Authenticode signature by
         the certificate updates are checked against (update.expectedCertThumbprint). Only the owner of that
         certificate can make one (tools\New-OwnerUnlock.ps1). It is never run, only read.
      2. PCSCANNER_DEMO_UNLOCK=yes - in the owner's PRIVATE working copy only (the full edition with src\remote AND a
         .git folder next to src). A public copy or an installed one ignores it.
    This is a local switch, not a protection: the code is open PowerShell. The real licence check comes with item 4.
    Decided once per process (Test-ProUnlocked) and logged once, without the key's content.
#>

$script:ProUnlockMarker = '# PCSCANNER-OWNER-UNLOCK v1'
$script:ProUnlockFileName = 'owner-unlock.ps1'
$script:ProUnlockEnvName = 'PCSCANNER_DEMO_UNLOCK'
$script:ProUnlock = $null

# Where a key file is looked for: next to a portable copy, and in the machine data folder of an installed one.
function Get-ProUnlockFilePaths {
    param([string]$AppRoot = $script:AppRoot)
    @(
        [IO.Path]::Combine($AppRoot, $script:ProUnlockFileName)
        [IO.Path]::Combine([Environment]::GetFolderPath('CommonApplicationData'), 'PCScanner', $script:ProUnlockFileName)
    )
}

# A key's text (its signature block left out): the marker line, then comment lines only - nothing that could run.
# Every other signed file of PC Scanner has code in it, so none of them works as a key. Pure.
function Test-ProUnlockText {
    param([AllowEmptyString()][string]$Text)
    $body = ConvertTo-UnsignedScript -Text $Text
    [regex]::IsMatch($body, '\A' + [regex]::Escape($script:ProUnlockMarker) + '(?:\r?\n#(?: [^\r\n]*)?)*(?:\r?\n)*\z')
}

# The Authenticode signature of a file (its own function: the tests give a stand-in).
function Get-ProUnlockSignature {
    param([Parameter(Mandatory)][string]$Path)
    Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
}

# One key file: Ok, and why not. Valid signature by exactly the expected certificate; no thumbprint set = never.
function Test-ProUnlockFile {
    param([Parameter(Mandatory)][string]$Path, [string]$Thumbprint = (Get-UpdateSetting -Name expectedCertThumbprint))
    $no = { param([string]$Why) [pscustomobject]@{ Ok = $false; Reason = $Why } }
    if (-not [IO.File]::Exists($Path)) { return & $no 'no key file' }
    if (-not $Thumbprint) { return & $no 'no certificate thumbprint is set (update.expectedCertThumbprint)' }
    try { $text = [IO.File]::ReadAllText($Path) } catch { return & $no 'the key file could not be read' }
    if (-not (Test-ProUnlockText -Text $text)) { return & $no 'not a key file (only its marker line and comment lines may be in it)' }
    try { $sig = Get-ProUnlockSignature -Path $Path } catch { return & $no 'its signature could not be read' }
    if ([string]$sig.Status -ne 'Valid') { return & $no "its signature is not valid ($($sig.Status))" }
    if (-not $sig.SignerCertificate -or [string]$sig.SignerCertificate.Thumbprint -ne $Thumbprint) { return & $no 'signed by another certificate' }
    [pscustomobject]@{ Ok = $true; Reason = $null }
}

# The owner's private working copy: the full edition AND a git repository next to src\. Never a release.
function Test-ProPrivateCopy {
    param([string]$AppRoot = $script:AppRoot, [string]$Edition = $script:Edition)
    [bool]($Edition -eq 'Full' -and [IO.Directory]::Exists([IO.Path]::Combine($AppRoot, '.git')))
}

# Unlocked or not, and by what (file / env / licence). Reads; changes nothing. The owner's key and the demo switch come
# first and keep working; then the Premium licence kept on this PC (src\premium\License.ps1: active, or within its 7
# days of grace without a connection).
function Resolve-ProUnlock {
    param([string]$AppRoot = $script:AppRoot, [string]$Edition = $script:Edition, [string]$EnvValue = [Environment]::GetEnvironmentVariable($script:ProUnlockEnvName),
        [scriptblock]$Licence = { if (Get-Command Get-PremiumLicenseUnlock -ErrorAction SilentlyContinue) { Get-PremiumLicenseUnlock } })
    $reasons = @()
    foreach ($path in Get-ProUnlockFilePaths -AppRoot $AppRoot) {
        $check = Test-ProUnlockFile -Path $path
        if ($check.Ok) { return [pscustomobject]@{ Unlocked = $true; Source = 'file'; Detail = $path } }
        if ($check.Reason -ne 'no key file') { $reasons += "${path}: $($check.Reason)" }
    }
    if ($EnvValue -eq 'yes') {
        if (Test-ProPrivateCopy -AppRoot $AppRoot -Edition $Edition) { return [pscustomobject]@{ Unlocked = $true; Source = 'env'; Detail = $script:ProUnlockEnvName } }
        $reasons += "$($script:ProUnlockEnvName) is ignored outside the owner's private working copy"
    }
    $kept = $null      # (not $licence: PowerShell's names ignore case - it would be the parameter)
    try { $kept = & $Licence } catch { $reasons += "the Premium licence could not be read: $($_.Exception.Message)" }
    if ($kept -and $kept.Unlocked) { return [pscustomobject]@{ Unlocked = $true; Source = 'licence'; Detail = "Premium licence ($($kept.State))" } }
    if ($kept -and $kept.State -and $kept.State -ne 'none') { $reasons += "the Premium licence is $($kept.State)" }
    [pscustomobject]@{ Unlocked = $false; Source = $null; Detail = ($reasons -join '; ') }
}

# PRO open on this PC? Decided once per process, logged once.
function Test-ProUnlocked {
    if ($null -eq $script:ProUnlock) {
        $script:ProUnlock = Resolve-ProUnlock
        $text = if ($script:ProUnlock.Unlocked) { "PRO: unlocked ($($script:ProUnlock.Source)$(if ($script:ProUnlock.Source -eq 'licence') { ": $($script:ProUnlock.Detail)" }))." }
        else { "PRO: locked$(if ($script:ProUnlock.Detail) { " ($($script:ProUnlock.Detail))" })." }
        if (Get-Command Write-Log -ErrorAction SilentlyContinue) { Write-Log $text }
    }
    [bool]$script:ProUnlock.Unlocked
}
