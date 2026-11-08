. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Rule of the code: <Name>.Collect.ps1 reads the PC (background), <Name>.ps1 only decides from the facts it gets.
# A decision file that reads the PC itself could not be tested with fake data - this test keeps it that way.
Describe 'Decision files never read the PC' {
    $forbidden = @(
        'Get-CimInstance', 'Get-WmiObject', 'Get-WinEvent', 'Get-PhysicalDisk', 'Get-StorageReliabilityCounter', 'Get-Partition',
        'Get-NetAdapter', 'Get-NetIPConfiguration', 'Test-Connection', 'Resolve-DnsName', 'Get-MpComputerStatus', 'Get-MpThreat',
        'Get-MpThreatDetection', 'Get-HotFix', 'Get-Service', 'Get-ItemProperty', 'Get-ChildItem', 'Get-BitLockerVolume',
        'Test-ComputerSecureChannel', 'Repair-WindowsImage', 'Get-Date', 'netsh', 'w32tm', 'dsregcmd', 'powercfg', 'ipconfig'
    )
    $files = Get-ChildItem (Join-Path $script:RepoRoot 'src\checks') -Filter '*.ps1' | Where-Object { $_.Name -notlike '*.Collect.ps1' }
    foreach ($file in $files) {
        It "$($file.Name) has a matching collector and calls no data-collection command" {
            Test-Path (Join-Path $file.DirectoryName ($file.BaseName + '.Collect.ps1')) | Should Be $true
            $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            # command calls only - the read-only commands shown on the cards are strings, not calls
            $calls = $ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true) |
                ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -in $forbidden } | Select-Object -Unique
            @($calls) -join ', ' | Should Be ''
        }
    }
}

Describe 'HTML report privacy filter' {
    It 'removes e-mail addresses, GUIDs, device instance IDs and MAC addresses' {
        $script:ReportNames = @()
        $text = Protect-ReportText -Text 'user a.b@contoso.com id {12345678-1234-1234-1234-123456789abc} dev PCI\VEN_8086&DEV_1234\3&11&0 mac 00-1A-2B-3C-4D-5E'
        $text | Should Not Match '@contoso|12345678-1234|VEN_8086|00-1A-2B'
    }
}
