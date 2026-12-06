<#
    Data collection for the Encryption (BitLocker / Device encryption) check. Read-only, BACKGROUND.

    PRIVACY: only the encryption STATE of the system drive is read. Recovery keys, recovery passwords
    and key protector IDs are never read, returned, shown, logged or copied. Get-BitLockerVolume
    returns objects that carry KeyProtector data, so only the state fields are picked immediately
    and the object itself is never passed on.
#>

# Suspended protection: how many restarts are left before Windows resumes it by itself (0 = suspended until someone
# resumes it). Win32_EncryptableVolume.GetSuspendCount only returns that number - no key data. $null if not readable.
function Get-EncryptionSuspendCount {
    param([string]$Drive)
    try {
        $ev = Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$Drive'" -ErrorAction Stop
        if (-not $ev) { return $null }
        $r = Invoke-CimMethod -InputObject $ev -MethodName GetSuspendCount -ErrorAction Stop
        if ([int]$r.ReturnValue -ne 0 -or $null -eq $r.SuspendCount) { return $null }
        [int]$r.SuspendCount
    }
    catch { $null }
}

function Get-EncryptionFacts {
    $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $edition = [string]$cv.EditionID
    $facts = [pscustomobject]@{
        Drive     = $env:SystemDrive
        Edition   = $edition
        IsHome    = $edition -like 'Core*'          # Core, CoreN, CoreSingleLanguage, CoreCountrySpecific = Home
        IsLaptop  = $false
        Source    = $null                            # 'cmdlet' / 'cim' / 'shell' / $null (not available)
        Status    = $null                            # FullyDecrypted / FullyEncrypted / EncryptionInProgress / DecryptionInProgress / ...Paused
        Protected = $null                            # $true / $false
        Protectors = $null                           # how many key protectors (count only); 0 = waiting for activation
        SuspendCount = $null                         # suspended: restarts left before Windows resumes it (0 = until resumed by hand)
        Percent   = $null
        Error     = $null
    }
    try { $facts.IsLaptop = [int](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).PCSystemType -eq 2 } catch { }

    # 1) and 2) need Administrator; without it each one waits ~5 s before "Access denied" - skip them
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { $facts.Error = 'Administrator rights are needed to read the encryption state' }

    # 1) Get-BitLockerVolume - state fields only
    if ($isAdmin -and (Get-Command -Name Get-BitLockerVolume -ErrorAction SilentlyContinue)) {
        try {
            $volume = Get-BitLockerVolume -MountPoint $facts.Drive -ErrorAction Stop
            $facts.Status = [string]$volume.VolumeStatus
            $facts.Protected = [string]$volume.ProtectionStatus -eq 'On'
            $facts.Percent = [double]$volume.EncryptionPercentage
            $facts.Protectors = @($volume.KeyProtector).Count      # a count only - never the protectors themselves
            $facts.Source = 'cmdlet'
            $volume = $null
            if ($facts.Status -eq 'FullyEncrypted' -and -not $facts.Protected -and $facts.Protectors -gt 0) { $facts.SuspendCount = Get-EncryptionSuspendCount -Drive $facts.Drive }
            return $facts
        }
        catch { $facts.Error = $_.Exception.Message }
    }

    # 2) Win32_EncryptableVolume properties (numeric, language independent; no methods are called)
    if ($isAdmin) { try {
        $ev = Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$($facts.Drive)'" -ErrorAction Stop
        if ($ev) {
            $conversion = @('FullyDecrypted', 'FullyEncrypted', 'EncryptionInProgress', 'DecryptionInProgress', 'EncryptionPaused', 'DecryptionPaused')
            $facts.Status = $conversion[[int]$ev.ConversionStatus]
            $facts.Protected = [int]$ev.ProtectionStatus -eq 1
            $facts.Source = 'cim'
            $facts.Error = $null
            return $facts
        }
    }
    catch { if (-not $facts.Error) { $facts.Error = $_.Exception.Message } } }

    # 3) Explorer's volume property (works without Administrator, but only says "protected" or not)
    try {
        $value = (New-Object -ComObject Shell.Application).NameSpace($facts.Drive).Self.ExtendedProperty('System.Volume.BitLockerProtection')
        # 1 on, 6 on (locked), 3 encrypting, 8 encrypted but waiting for activation (no protector yet).
        # 5 is documented inconsistently (suspended / on) - not guessed: then the state stays unknown.
        switch ([int]$value) {
            { $_ -in 1, 6 } { $facts.Status = 'FullyEncrypted'; $facts.Protected = $true; $facts.Source = 'shell' }
            3 { $facts.Status = 'EncryptionInProgress'; $facts.Protected = $false; $facts.Source = 'shell' }
            8 { $facts.Status = 'FullyEncrypted'; $facts.Protected = $false; $facts.Protectors = 0; $facts.Source = 'shell' }
        }
    }
    catch { }
    return $facts
}
