<#
    Run by the installer's uninstaller (installer\PCScanner.iss) with Administrator rights, from Program Files, before
    the app's files are removed:
      - the guardian's scheduled tasks go, whoever registered them (names as in src\guardian\Guardian.Loop.ps1), and
        every task in the Task Scheduler folder \PC Scanner\ (start without prompt of every account, the disk reader),
        then that folder
      - -RemoveData (only when the person said Yes): %ProgramData%\PCScanner and THIS account's %LOCALAPPDATA%\PCScanner.
        Other accounts' folders are never touched.
    The data is removed without following links: a junction or symbolic link inside (the guardian's folder is writable by
    every user, so one could have been put there to point at C:\Windows) is removed as a link - what it points to stays.
      powershell -NoProfile -ExecutionPolicy Bypass -File Uninstall.ps1 [-RemoveData]
#>
param([switch]$RemoveData)

$script:UninstallTaskNames = @('PC Scanner Guardian (log on)', 'PC Scanner Guardian (idle, on mains power)')
$script:UninstallDataFolder = 'PCScanner'
$script:UninstallTaskFolder = '\PC Scanner\'

# The guardian's tasks of every user (they are registered in the root folder of the Task Scheduler).
function Remove-PcScannerTasks {
    param([string[]]$Names = $script:UninstallTaskNames)
    $removed = @()
    foreach ($task in @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $Names -contains $_.TaskName -or $_.TaskPath -eq $script:UninstallTaskFolder })) {
        try { Unregister-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -Confirm:$false -ErrorAction Stop; $removed += $task.TaskName } catch { }
    }
    Remove-PcScannerTaskFolder
    $removed
}

# The empty folder \PC Scanner\ of the Task Scheduler (only when empty: Windows refuses otherwise).
function Remove-PcScannerTaskFolder {
    try {
        $service = New-Object -ComObject Schedule.Service
        $service.Connect()
        $service.GetFolder('\').DeleteFolder($script:UninstallTaskFolder.Trim('\'), 0)
    }
    catch { }
}

# Removes a folder and everything in it WITHOUT following a junction or symbolic link: a link is removed itself.
function Remove-DataTree {
    param([Parameter(Mandatory)][string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return }
    $isLink = ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0
    if ($item.PSIsContainer) {
        if (-not $isLink) {
            foreach ($child in @([IO.Directory]::GetFileSystemEntries($Path))) { Remove-DataTree -Path $child }
        }
        [IO.File]::SetAttributes($Path, [IO.FileAttributes]::Directory)
        [IO.Directory]::Delete($Path, $false)          # never recursive: a link goes as a link
    }
    else {
        [IO.File]::SetAttributes($Path, [IO.FileAttributes]::Normal)
        [IO.File]::Delete($Path)
    }
}

function Invoke-PcScannerUninstall {
    param([switch]$RemoveData)
    [void](Remove-PcScannerTasks)
    if ($RemoveData) {
        foreach ($root in @([Environment]::GetFolderPath('CommonApplicationData'), [Environment]::GetFolderPath('LocalApplicationData'))) {
            if (-not $root) { continue }
            try { Remove-DataTree -Path (Join-Path $root $script:UninstallDataFolder) } catch { }
        }
    }
}

# Run, not dot-sourced (the tests only load the functions).
if ($MyInvocation.InvocationName -ne '.') { Invoke-PcScannerUninstall -RemoveData:$RemoveData }
