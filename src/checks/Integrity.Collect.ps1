<#
    Data collection for the System files check (Full scan only). Read-only, BACKGROUND.
    Repair-WindowsImage -CheckHealth only reads the flag Windows keeps about component store
    corruption: it takes seconds, repairs nothing and needs Administrator.
#>

function Get-IntegrityFacts {
    $facts = [pscustomobject]@{ State = $null; RestartNeeded = $false; Error = $null }
    try {
        $result = Repair-WindowsImage -Online -CheckHealth -ErrorAction Stop
        $facts.State = [string]$result.ImageHealthState          # Healthy / Repairable / NonRepairable
        $facts.RestartNeeded = [bool]$result.RestartNeeded
    }
    catch { $facts.Error = $_.Exception.Message }
    return $facts
}
