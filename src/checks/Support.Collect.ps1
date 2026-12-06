<#
    Data collection for the "Windows support and licence" check. Read-only, BACKGROUND worker.
    Uses src\engine and checks\Office.Collect.ps1: Office is found exactly the way
    the Office check finds it (Get-OfficeInstall).

    PRIVACY: the licence is read as a status number and its channel (Retail / OEM / Volume) only - the
    product key, even the partial one, is never selected. No device IDs (TPM, firmware) are read.
#>

$SupportWindowsAppId = '55c92734-d682-4d71-983e-d6ec3f16059f'      # SoftwareLicensingProduct ApplicationID of Windows

function Get-SupportRegValue {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)
    try { (Get-Item -Path $Path -ErrorAction Stop).GetValue($Name) } catch { $null }
}

# Version, edition and build; Insider = enrolled in the Windows Insider programme (Settings > Windows Update >
# Windows Insider Program writes these keys).
function Get-WindowsVersionFacts {
    $cv = Get-Item -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -Property Caption, ProductType -ErrorAction Stop
    $selfHost = 'HKLM:\SOFTWARE\Microsoft\WindowsSelfHost'
    $branch = @([string](Get-SupportRegValue -Path "$selfHost\Applicability" -Name 'BranchName'), [string](Get-SupportRegValue -Path "$selfHost\UI\Selection" -Name 'UIBranch')) | Where-Object { $_ } | Select-Object -First 1
    $preview = Get-SupportRegValue -Path "$selfHost\Applicability" -Name 'EnablePreviewBuilds'
    [pscustomobject]@{
        Caption          = ([string]$os.Caption -replace '^Microsoft\s+', '').Trim()
        Edition          = [string]$cv.GetValue('EditionID')
        DisplayVersion   = $(if ($cv.GetValue('DisplayVersion')) { [string]$cv.GetValue('DisplayVersion') } else { [string]$cv.GetValue('ReleaseId') })
        Build            = [int]$cv.GetValue('CurrentBuild')
        Ubr              = [int]$cv.GetValue('UBR')
        InstallationType = [string]$cv.GetValue('InstallationType')
        Server           = [int]$os.ProductType -ne 1
        Insider          = [bool]$branch -and ($null -eq $preview -or [int]$preview -ne 0)
        InsiderBranch    = Get-ValueOrNull $branch
    }
}

# Status number (0 unlicensed, 1 licensed, 2-6 grace / notification) and channel only.
function Get-LicenceFacts {
    # "PartialProductKey IS NOT NULL" picks the Windows product that has a key installed; the key is not selected
    $products = @(Get-CimInstance -ClassName SoftwareLicensingProduct -Filter "ApplicationID='$SupportWindowsAppId' AND PartialProductKey IS NOT NULL" `
            -Property LicenseStatus, ProductKeyChannel, GracePeriodRemaining -ErrorAction Stop)
    if (-not $products.Count) { return [pscustomobject]@{ Status = 0; Channel = $null; GraceMinutes = $null; Found = $false } }
    $product = @($products | Sort-Object { if ([int]$_.LicenseStatus -eq 1) { 0 } else { 1 } })[0]
    [pscustomobject]@{ Status = [int]$product.LicenseStatus; Channel = [string]$product.ProductKeyChannel; GraceMinutes = [int]$product.GracePeriodRemaining; Found = $true }
}

# Windows 10 Extended Security Updates: an ESU add-on licence (its name / description says "ESU") that is activated.
# Found = an ESU licence is installed; Active = one of them is licensed (LicenseStatus 1). Status only, never a key.
function Get-EsuFacts {
    $products = @(Get-CimInstance -ClassName SoftwareLicensingProduct -Filter "ApplicationID='$SupportWindowsAppId' AND PartialProductKey IS NOT NULL" `
            -Property Name, Description, LicenseStatus -ErrorAction Stop | Where-Object { ('{0} {1}' -f $_.Name, $_.Description) -match '\bESU\b' })
    [pscustomobject]@{ Found = $products.Count -gt 0; Active = @($products | Where-Object { [int]$_.LicenseStatus -eq 1 }).Count -gt 0 }
}

# Administrator: Win32_Tpm (+ Get-Tpm for "ready"). Without: tpmtool, whose first two lines are always
# "present" and "version" (the labels may be translated, so only their order and values are used).
function Get-TpmFacts {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($isAdmin) {
        $tpm = Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftTpm' -ClassName Win32_Tpm -ErrorAction Stop
        if (-not $tpm) { return [pscustomobject]@{ Present = $false; Version = $null; Ready = $null; Source = 'cim' } }
        $ready = try { [bool](Get-Tpm -ErrorAction Stop).TpmReady } catch { $null }
        return [pscustomobject]@{ Present = $true; Version = ([string]$tpm.SpecVersion).Split(',')[0].Trim(); Ready = $ready; Source = 'cim' }
    }
    $values = @(& (Join-Path ([Environment]::SystemDirectory) 'tpmtool.exe') getdeviceinformation 2>$null |
            Where-Object { [string]$_ -match '^\s*-?[^:]+:\s*(.*)$' } | ForEach-Object { ([string]$_ -replace '^\s*-?[^:]+:\s*', '').Trim() })
    if (-not $values.Count -or $values[0] -notin 'True', 'False') { throw 'Administrator rights are needed to read the TPM' }
    if ($values[0] -eq 'False') { return [pscustomobject]@{ Present = $false; Version = $null; Ready = $null; Source = 'tpmtool' } }
    [pscustomobject]@{ Present = $true; Version = $(if ($values.Count -gt 1 -and $values[1] -match '^\d+\.\d+$') { $values[1] } else { $null }); Ready = $null; Source = 'tpmtool' }
}

# UEFI or legacy BIOS, and the Secure Boot state Windows records at start-up (readable without Administrator).
function Get-FirmwareFacts {
    $state = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State'
    $secureBoot = Get-SupportRegValue -Path $state -Name 'UEFISecureBootEnabled'
    $type = [Environment]::GetEnvironmentVariable('firmware_type')
    [pscustomobject]@{
        Uefi       = $(if ($type) { $type -eq 'UEFI' } else { Test-Path -Path $state })
        SecureBoot = $(if ($null -ne $secureBoot) { [int]$secureBoot -eq 1 } else { $null })
    }
}

# The basic Windows 11 requirements PC Scanner can read (the CPU list is Microsoft's and not checked).
function Get-HardwareFacts {
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem -Property TotalPhysicalMemory -ErrorAction Stop
    $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -Property Size -ErrorAction SilentlyContinue
    [pscustomobject]@{
        RamGB  = [math]::Round([double]$cs.TotalPhysicalMemory / 1GB, 1)
        DiskGB = $(if ($disk) { [math]::Round([double]$disk.Size / 1GB) } else { $null })
        Is64   = [Environment]::Is64BitOperatingSystem
    }
}

function Get-SupportFacts {
    $facts = [pscustomobject]@{ Now = Get-Date; Windows = $null; Licence = $null; Esu = $null; Tpm = $null; Firmware = $null; Hardware = $null; Office = $null; Errors = @{} }
    $parts = [ordered]@{
        windows  = { $facts.Windows = Get-WindowsVersionFacts }
        licence  = { $facts.Licence = Get-LicenceFacts }
        esu      = { if ($facts.Windows -and -not $facts.Windows.Server -and [int]$facts.Windows.Build -lt 22000) { $facts.Esu = Get-EsuFacts } }      # Windows 10 only
        tpm      = { $facts.Tpm = Get-TpmFacts }
        firmware = { $facts.Firmware = Get-FirmwareFacts }
        hardware = { $facts.Hardware = Get-HardwareFacts }
        office   = { $facts.Office = Get-OfficeInstall }
    }
    foreach ($name in $parts.Keys) {
        try { & $parts[$name] } catch { $facts.Errors[$name] = $_.Exception.Message }
    }
    $facts
}
