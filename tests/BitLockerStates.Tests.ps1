. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Encryption.Collect.ps1')

# BitLocker: a routine suspension, waiting for activation, encrypting or BitLocker off are not faults - never Critical.
# A stuck state (suspended with no restart limit, encryption paused half-way, state not readable) still shows.

function Get-Enc { param($Facts) Get-Card @(ConvertTo-EncryptionResults -Facts $Facts) }

Describe 'BitLocker: routine states are not Critical' {
    It 'suspended for the next restart(s) (BIOS / Windows update) = Info, "resumes automatically"' {
        $card = Get-Enc (New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -Protectors 2 -SuspendCount 1)
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'encSuspended'
        Get-ResultText $card 'summary' | Should Match 'Resumes automatically'
        Get-HealthScore -Results @($card) | Should Be 100
    }
    It 'suspended, restarts left not readable = Info (never a guessed fault)' {
        (Get-Enc (New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -Protectors 2 -SuspendCount $null)).Severity | Should Be 'Info'
    }
    It 'waiting for activation (no key protector yet) = Info' {
        $card = Get-Enc (New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -Protectors 0)
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'encWaiting'
    }
    It 'encryption in progress = Info' {
        $card = Get-Enc (New-EncryptionFacts -Status 'EncryptionInProgress' -Protected $false)
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'encInProgress'
    }
    It 'no state of BitLocker is ever Critical' {
        $states = @(
            @{ Status = 'FullyEncrypted'; Protected = $false; Protectors = 2; SuspendCount = 0 }
            @{ Status = 'FullyEncrypted'; Protected = $false; Protectors = 2; SuspendCount = 3 }
            @{ Status = 'FullyEncrypted'; Protected = $false; Protectors = 0; SuspendCount = $null }
            @{ Status = 'EncryptionInProgress'; Protected = $false; Protectors = 1; SuspendCount = $null }
            @{ Status = 'EncryptionPaused'; Protected = $false; Protectors = 1; SuspendCount = $null }
            @{ Status = 'DecryptionInProgress'; Protected = $false; Protectors = 1; SuspendCount = $null }
            @{ Status = 'FullyDecrypted'; Protected = $false; Protectors = 0; SuspendCount = $null }
        )
        foreach ($s in $states) {
            foreach ($laptop in $true, $false) {
                $facts = New-EncryptionFacts -Status $s.Status -Protected $s.Protected -Protectors $s.Protectors -SuspendCount $s.SuspendCount -IsLaptop $laptop
                (Get-Enc $facts).Severity | Should Not Be 'Critical'
            }
        }
    }
}

Describe 'BitLocker off: at most a Warning, may be accepted as "my setting"' {
    It 'off on a Pro laptop = Warning, can be accepted without the extra warning' {
        $card = Get-Enc (New-EncryptionFacts -Status 'FullyDecrypted' -Protected $false -Protectors 0 -IsLaptop $true)
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'encOffLaptop'
        $card.Source = 'Live'
        Test-CanAcknowledge -Result $card | Should Be $true
        Test-AcknowledgeNeedsWarning -Result $card | Should Be $false
    }
    It 'off on a desktop = OK (info), off on Home = OK (info)' {
        (Get-Enc (New-EncryptionFacts -Status 'FullyDecrypted' -Protected $false -Protectors 0 -IsLaptop $false)).Severity | Should Be 'OK'
        (Get-Enc (New-EncryptionFacts -Status 'FullyDecrypted' -Protected $false -Protectors 0 -IsHome $true)).Severity | Should Be 'OK'
    }
}

Describe 'BitLocker: a really stuck state still shows' {
    It 'suspended with no restart limit (will not resume by itself) = Warning, not accepted as a setting' {
        $card = Get-Enc (New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -Protectors 2 -SuspendCount 0)
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'encSuspendedHeld'
        $card.Source = 'Live'
        Test-CanAcknowledge -Result $card | Should Be $false
        Get-HealthScore -Results @($card) | Should Be 96
    }
    It 'encryption paused half-way = Warning' {
        $card = Get-Enc (New-EncryptionFacts -Status 'EncryptionPaused' -Protected $false)
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'encPaused'
    }
    It 'state not readable (error) = Not checked' {
        $facts = New-EncryptionFacts -Status '' -Protected $false
        $facts.Status = $null; $facts.Error = 'Access denied'
        $card = Get-Card @(ConvertTo-EncryptionResults -Facts $facts)
        $card.Severity | Should Be 'Unknown'
    }
    It 'texts in both languages' {
        $routine = Get-Enc (New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -Protectors 2 -SuspendCount 1)
        $held = Get-Enc (New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -Protectors 2 -SuspendCount 0)
        Get-ResultText $held 'summary' | Should Match 'Will not resume by itself'
        Set-Language -Code 'uk'
        try {
            Get-ResultText $routine 'title' | Should Match 'тимчасово призупинено'
            Get-ResultText $routine 'summary' | Should Match 'Відновиться автоматично'
            Get-ResultText $held 'summary' | Should Match 'Сам не відновиться'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'BitLocker collector: restarts left (a number only)' {
    # a real (client-only) CIM object: Invoke-CimMethod -InputObject only takes a CimInstance
    function New-FakeVolume { New-CimInstance -ClassName Win32_EncryptableVolume -Namespace 'root/cimv2/Security/MicrosoftVolumeEncryption' -Property @{ DriveLetter = 'C:' } -ClientOnly }
    It 'GetSuspendCount read = that number' {
        Mock Get-CimInstance { New-FakeVolume }
        Mock Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 0; SuspendCount = 1 } }
        Get-EncryptionSuspendCount -Drive 'C:' | Should Be 1
    }
    It 'suspended until resumed = 0' {
        Mock Get-CimInstance { New-FakeVolume }
        Mock Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 0; SuspendCount = 0 } }
        Get-EncryptionSuspendCount -Drive 'C:' | Should Be 0
    }
    It 'an error = not read ($null), never 0' {
        Mock Get-CimInstance { throw 'Access denied' }
        $null -eq (Get-EncryptionSuspendCount -Drive 'C:') | Should Be $true
        Mock Get-CimInstance { New-FakeVolume }
        Mock Invoke-CimMethod { [pscustomobject]@{ ReturnValue = 2147942405; SuspendCount = $null } }
        $null -eq (Get-EncryptionSuspendCount -Drive 'C:') | Should Be $true
    }
}
