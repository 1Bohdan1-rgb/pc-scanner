<#
    The guardian's disk reader (1.2, item 3c): run by the SYSTEM task "\PC Scanner\Disk health reader" (src\setup\
    ElevatedTask.ps1), at start-up and once a day. It READS ONLY: each physical disk's reliability counters (wear,
    temperature and its limit - Get-StorageReliabilityCounter needs Administrator rights, which the guardian has not) and
    writes them into %ProgramData%\PCScanner\disk-counters.json, which only Administrators / SYSTEM may write and the
    guardian reads (Read-DiskCounterFile). Disk numbers only: no serial number, no name.

    Before reading anything it checks, as every elevated start does, that this copy is installed and that nothing in its
    folder can be changed by anyone but administrators; and that the data folder is PC Scanner's own (trusted). Anything
    wrong: nothing is written (exit code 3 / 4 / 5).
#>
$ErrorActionPreference = 'Stop'
$env:PSModulePath = [IO.Path]::Combine([Environment]::GetFolderPath('System'), 'WindowsPowerShell\v1.0\Modules')      # Windows' own modules only
$setup = [IO.Path]::Combine([IO.Path]::GetDirectoryName($PSScriptRoot), 'setup')
. ([IO.Path]::Combine($setup, 'DataPaths.ps1'))
. ([IO.Path]::Combine($setup, 'ElevatedTask.ps1'))

# The records of all disks (counters $null where a disk gives none).
function Get-DiskCounterRecords {
    @(Get-PhysicalDisk | ForEach-Object {
            $counter = $null
            try { $counter = $_ | Get-StorageReliabilityCounter -ErrorAction Stop } catch { }
            ConvertTo-DiskCounterRecord -Disk $_ -Counter $counter
        })
}

function Invoke-DiskCounterReader {
    param([string]$AppRoot = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($PSScriptRoot)))
    if ((Get-AppInstallKind -AppRoot $AppRoot) -ne 'installed') { return 3 }
    if (@(Get-AppTreeProblems -Root $AppRoot).Count) { return 4 }
    $folder = [IO.Path]::Combine([Environment]::GetFolderPath('CommonApplicationData'), $script:DataFolderName)
    if (-not [IO.Directory]::Exists($folder) -or -not (Test-DataFolderTrusted -View (Get-PathAclView -Path $folder -IsFolder $true))) { return 5 }
    $json = [ordered]@{ ReadAt = [DateTime]::UtcNow.ToString('o', [Globalization.CultureInfo]::InvariantCulture); Disks = @(Get-DiskCounterRecords) } | ConvertTo-Json -Depth 4
    $path = [IO.Path]::Combine($folder, $script:DiskCountersFile)
    $temp = "$path.new"
    [IO.File]::WriteAllText($temp, $json, (New-Object Text.UTF8Encoding $false))
    if ([IO.File]::Exists($path)) { [IO.File]::Replace($temp, $path, $null) } else { [IO.File]::Move($temp, $path) }
    0
}

if ($MyInvocation.InvocationName -ne '.') { exit (Invoke-DiskCounterReader) }
