<#
    REAL check: Encryption (BitLocker / Device encryption) of the system drive. Read-only.
    Facts: Get-EncryptionFacts (Encryption.Collect.ps1). Never shows or logs keys or protector IDs.

      enc-1   encrypted + protection on                         OK
              encrypted but protection off (suspended)          Critical (any edition)
              encrypting / decrypting                           OK / Warning
              not encrypted: Pro/Enterprise laptop              Warning
                             Pro/Enterprise desktop             OK (info)
                             Home                               OK (info: no BitLocker on Home)
              state not readable: Home = info, others = grey card
    Profile "home" (PC Scanner setting, not the Windows edition): every "not protected" state above
    (off, suspended, decrypting, not available) is Info instead of Warning / Critical.
#>

$script:EncryptionCommands = @{
    State = 'Get-BitLockerVolume -MountPoint DRIVE | Select-Object MountPoint, VolumeStatus, ProtectionStatus, EncryptionPercentage'
}

function ConvertTo-EncryptionResults {
    param([Parameter(Mandatory)]$Facts)
    $command = $script:EncryptionCommands.State.Replace('DRIVE', $Facts.Drive)
    $textArgs = @{ drive = $Facts.Drive; edition = $(if ($Facts.IsHome) { '@enc.home' } else { $Facts.Edition }); percent = [double]$Facts.Percent }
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
    if ($Facts.Status -eq 'FullyEncrypted' -and -not $Facts.Protected -and $Facts.Protectors -eq 0) { return (& $new 'Warning' 'encWaiting') }
    if ($encrypted -and -not $Facts.Protected -and $Facts.Status -eq 'FullyEncrypted') { return (& $new 'Critical' 'encSuspended') }
    if ($Facts.Status -match 'Paused|Suspended') { return (& $new 'Warning' 'encPaused') }
    if ($Facts.Status -like 'Encryption*') { return (& $new 'OK' 'encInProgress') }
    if ($Facts.Status -like 'Decryption*') { return (& $new 'Warning' 'encDecrypting') }
    # not encrypted
    if ($Facts.IsHome) { return (& $new 'OK' 'encHomeOff') }
    if ($Facts.IsLaptop) { return (& $new 'Warning' 'encOffLaptop') }
    return (& $new 'OK' 'encOffDesktop')
}
