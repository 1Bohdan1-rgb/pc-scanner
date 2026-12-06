. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
if (-not (Test-DevFile 'tools\TestPaidFlows.ps1')) {          # tools\ is not in this edition
    Describe 'Paid flows harness: tools\TestPaidFlows.ps1' { It 'tools\TestPaidFlows.ps1 is not in this edition' { Set-TestInconclusive -Message 'no tools\ in this edition' } }
    return
}
. (Join-Path $script:RepoRoot 'tools\TestPaidFlows.ps1')          # dot-sourced: only its pure helpers

# tools\TestPaidFlows.ps1: the developer's harness for the paid mechanisms on a throwaway VM. It must never reach a
# release, never touch a licence or a payment, use the app's own code, and install a driver only after a "y" and a
# restore point that was really created. Its run needs Administrator rights and an installed copy: not run here.

$script:Harness = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\TestPaidFlows.ps1') -Raw -Encoding UTF8

Describe 'Paid flows harness: what it is allowed to be' {
    It 'parses' {
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseInput($script:Harness, [ref]$null, [ref]$errors)
        @($errors).Count | Should Be 0
    }
    It 'never in a release: tools\ is not exported, and a ZIP with it is refused' {
        $export = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Export-Public.ps1') -Raw
        $export | Should Match ([regex]::Escape("`$folders = @('src', 'assets\guardian')"))
        . (Join-Path $script:RepoRoot 'tools\PublicRelease.ps1')
        $script:PrivateFolders -contains 'tools' | Should Be $true
    }
    It 'no licence, no Freemius, no payment - and thresholds.json is not changed (a copy of the guardian''s config)' {
        $code = $script:Harness -replace '(?s)<#.*?#>', ''          # the code, not its header (which says "no Freemius")
        $code | Should Not Match '(?i)freemius|checkout|purchase|licen[cs]e key|Set-Content[^\n]*thresholds|WriteAllText[^\n]*thresholds'
        $script:Harness | Should Match ([regex]::Escape('$config.enabled = $true          # a copy for this test: thresholds.json is not changed'))
    }
    It 'only as Administrator, against an installed copy, with the app''s own code from it' {
        $script:Harness | Should Match ([regex]::Escape("IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)"))
        $script:Harness | Should Match ([regex]::Escape(". `$pcsAppScript"))
        foreach ($name in 'Register-GuardianSchedule', 'Enable-ElevatedStart', 'Disable-ElevatedStart', 'Get-AppTreeProblems', 'Initialize-GuardianPet', 'Show-GuardianPetFolder',
            'Get-DeviceFacts', 'Get-DriverUpdateFacts', 'Get-DeviceDriverInstallOffers', 'New-RestorePoint', 'Install-DeviceDriver') {
            $script:Harness | Should Match ([regex]::Escape($name))
            $script:Harness | Should Not Match ("(?m)^function $([regex]::Escape($name))\b")          # used, never redefined
        }
    }
    It 'a driver only after a "y", and only when the restore point was really created' {
        $flow = [regex]::Match($script:Harness, '(?s)function Invoke-DriverFlow \{.*?\n\}').Value
        $ask = $flow.IndexOf("-ne 'y') { Write-Info 'Скасовано - нічого не змінено.'; return }")
        $point = $flow.IndexOf('$rp = Invoke-RestorePointTest')
        $required = $flow.IndexOf('if (-not $rp.Created) {')
        $install = $flow.IndexOf('Install-DeviceDriver -UpdateId $chosen')
        foreach ($i in $ask, $point, $required, $install) { $i | Should BeGreaterThan 0 }
        ($ask -lt $point -and $point -lt $required -and $required -lt $install) | Should Be $true
        ([regex]::Matches($flow, 'Install-DeviceDriver -UpdateId')).Count | Should Be 1
    }
    It 'cleans up after itself: a menu item removes every task it can register' {
        $remove = [regex]::Match($script:Harness, '(?s)function Invoke-GuardianRemove \{.*?\n\}').Value
        $remove | Should Match 'Register-GuardianSchedule -Disable'
        $remove | Should Match 'Disable-ElevatedStart'
        $script:Harness | Should Match "'6' \{ Invoke-GuardianRemove \}"
    }
    It 'the guard test only calls what must refuse (an update that does not exist, a device without an error, not an id)' {
        $guard = [regex]::Match($script:Harness, '(?s)function Invoke-DriverGuardTest \{.*?\n\}').Value
        ([regex]::Matches($guard, 'Install-DeviceDriver -UpdateId (\(\[guid\]::NewGuid\(\)\.ToString\(\)\)|''not-a-guid'')')).Count | Should Be 3
    }
}

Describe 'Paid flows harness: what it prints' {
    $target = { param([int]$Code = 28, [bool]$Display = $false) [pscustomobject]@{ CardId = 'drv-0123456789'; Code = $Code; IsDisplay = $Display } }
    It 'installable: how many exact offers and the one chosen' {
        Get-PaidTestDriverVerdict -Target (& $target) -Tied @([pscustomobject]@{ Match = 'exact' }) -Install ([pscustomobject]@{ Offers = @([pscustomobject]@{ Id = 'u1' }); Selected = 'u1' }) | Should Match '^МОЖНА ВСТАНОВИТИ: 1 .*u1'
    }
    It 'nothing offered: "nothing to install" - a valid result' {
        Get-PaidTestDriverVerdict -Target (& $target) -Tied @() -Install $null | Should Match 'нема що ставити.*валідний результат'
    }
    It 'only a generic driver, or a display adapter not failing with 43 / 28: says which rule' {
        Get-PaidTestDriverVerdict -Target (& $target) -Tied @([pscustomobject]@{ Match = 'compatible' }) -Install $null | Should Match 'лише загальний драйвер'
        Get-PaidTestDriverVerdict -Target (& $target -Code 10 -Display $true) -Tied @([pscustomobject]@{ Match = 'exact' }) -Install $null | Should Match 'відеоадаптер з кодом 10.*43 / 28'
    }
    It 'a task: where it runs from and with what rights; none = "not registered"' {
        Format-PaidTestTask -Task $null | Should Match 'не зареєстровано'
        $task = [pscustomobject]@{ TaskPath = '\PC Scanner\'; TaskName = 'Disk health reader'
            Principal = [pscustomobject]@{ UserId = 'SYSTEM'; RunLevel = 'Highest'; LogonType = 'ServiceAccount' }
            Actions = @([pscustomobject]@{ Execute = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'; Arguments = '-File "C:\Program Files\PC Scanner\src\guardian\DiskCounters.ps1"'; WorkingDirectory = '' }) }
        $text = Format-PaidTestTask -Task $task
        $text | Should Match ([regex]::Escape('\PC Scanner\Disk health reader'))
        $text | Should Match 'RunLevel: Highest'
        $text | Should Match ([regex]::Escape('C:\Program Files\PC Scanner\src\guardian\DiskCounters.ps1'))
    }
}
