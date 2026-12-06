<#
    REAL check: Encryption (BitLocker / Device encryption) of the system drive. Read-only.
    Facts: Get-EncryptionFacts (Encryption.Collect.ps1). Never shows or logs keys or protector IDs.

      enc-1   encrypted + protection on                         OK
              suspended, Windows resumes it by itself           Info (routine: BIOS / Windows updates suspend it
              (restarts left > 0, or not readable)                    for one or a few restarts)
              suspended until resumed by hand (restarts left 0) Warning (stuck: the key stays in the clear)
              waiting for activation (no key protector yet)     Info (new PC, Device encryption in progress)
              encrypting                                        Info (in progress)
              encryption / decryption paused                    Warning (stuck half-way)
              decrypting                                        Warning
              not encrypted: Pro/Enterprise laptop              Warning (may be accepted as "my setting")
                             Pro/Enterprise desktop             OK (info)
                             Home                               OK (info: no BitLocker on Home)
              state not readable: Home = info, others = grey card
              Never Critical: a state of BitLocker is a choice or a step in progress, not a broken PC.
    Profile "home" (PC Scanner setting, not the Windows edition): every "not protected" state above
    (off, suspended, decrypting, not available) is Info instead of Warning / Critical.
#>

$script:EncryptionCommands = @{
    State = 'Get-BitLockerVolume -MountPoint DRIVE | Select-Object MountPoint, VolumeStatus, ProtectionStatus, EncryptionPercentage'
}

function ConvertTo-EncryptionResults {
    param([Parameter(Mandatory)]$Facts)
    $command = $script:EncryptionCommands.State.Replace('DRIVE', $Facts.Drive)
    $restarts = if ($Facts.PSObject.Properties['SuspendCount'] -and $null -ne $Facts.SuspendCount) { [int]$Facts.SuspendCount } else { $null }
    # the percentage only comes with Administrator rights (Get-BitLockerVolume): without it "unknown", never "0 %"
    $done = if ($null -ne $Facts.Percent) { [scriptblock]::Create("Get-Text -Key 'enc.percentValue' -Arguments @{ n = $([double]$Facts.Percent) }") } else { '@' + (Get-RightsTextKey 'enc.percentUnknown') }
    $textArgs = @{ drive = $Facts.Drive; edition = $(if ($Facts.IsHome) { '@enc.home' } else { $Facts.Edition }); done = $done }
    $homeProfile = $script:Profile -eq 'home'
    $new = {
        param($Severity, $Key)
        if ($homeProfile -and $Severity -ne 'Unknown' -and $Key -notin 'encOn', 'encDeviceOn', 'encInProgress') { $Severity = 'Info' }
        New-ScanResult -Id 'enc-1' -CheckId 'bitlocker' -Severity $Severity -TextKey $Key -Command $command -TextArgs $textArgs
    }

    if (-not $Facts.Status) {
        # Home has no BitLocker management; elsewhere "nothing to ask" (no cmdlet, no class) also means not available
        if ($Facts.IsHome) { return (& $new 'OK' 'encNotAvailable') }
        if (-not $Facts.Error) { return (& $new 'OK' 'encNotAvailable') }
        return (New-CheckFailedResult -CheckId 'bitlocker' -Id 'enc-1-error' -PartKey 'enc.part.state' -Message $Facts.Error -Command $command)
    }
    $encrypted = $Facts.Status -in 'FullyEncrypted', 'EncryptionInProgress', 'EncryptionPaused'
    if ($Facts.Status -eq 'FullyEncrypted' -and $Facts.Protected) { return (& $new 'OK' $(if ($Facts.IsHome) { 'encDeviceOn' } else { 'encOn' })) }
    # encrypted with a clear key and no protector yet (new Windows 11 PC, local account): waiting for activation
    if ($Facts.Status -eq 'FullyEncrypted' -and -not $Facts.Protected -and $Facts.Protectors -eq 0) { return (& $new 'Info' 'encWaiting') }
    # encrypted, not protected, but how many key protectors could not be read (CIM fallback): suspended and waiting
    # for activation cannot be told apart - not checked, never guessed
    if ($Facts.Status -eq 'FullyEncrypted' -and -not $Facts.Protected -and $null -eq $Facts.Protectors) {
        return (New-CheckFailedResult -CheckId 'bitlocker' -Id 'enc-1-error' -PartKey 'enc.part.state' -Message ('@' + (Get-RightsTextKey 'enc.unreadable.protectors')) -Command $command)
    }
    if ($encrypted -and -not $Facts.Protected -and $Facts.Status -eq 'FullyEncrypted') {
        # suspended by hand with no restart limit: protection never comes back by itself - the stuck case
        if ($restarts -eq 0) { return (& $new 'Warning' 'encSuspendedHeld') }
        # routine (updates suspend it for the next restart(s)); restarts left not readable = still not a fault
        return (& $new 'Info' 'encSuspended')
    }
    if ($Facts.Status -match 'Paused|Suspended') { return (& $new 'Warning' 'encPaused') }
    if ($Facts.Status -like 'Encryption*') { return (& $new 'Info' 'encInProgress') }
    if ($Facts.Status -like 'Decryption*') { return (& $new 'Warning' 'encDecrypting') }
    # not encrypted
    if ($Facts.IsHome) { return (& $new 'OK' 'encHomeOff') }
    if ($Facts.IsLaptop) { return (& $new 'Warning' 'encOffLaptop') }
    return (& $new 'OK' 'encOffDesktop')
}
