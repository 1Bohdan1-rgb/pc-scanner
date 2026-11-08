<#
    The "show details" lists on the cards. Read-only, BACKGROUND runspace, loaded after the collector it builds on:
      startup    Performance.Collect.ps1 (Get-StartupItems): the same read as the card
      memory     Performance.Collect.ps1: all running programs, measured the same way as the card
      services   Hygiene.Collect.ps1: the same read as the card, with the ones that are normally stopped

    PRIVACY: names and numbers only. Command lines, file paths and service accounts are never returned.
#>

function Get-StartupDetails {
    [pscustomobject]@{ Items = @(Get-StartupItems) }
}

function Get-ProcessDetails {
    param([int]$Seconds = 3, [int]$MemoryCount = 15, [int]$CpuCount = 10)
    $memory = @(Select-TopMemoryPrograms -Processes @(Get-Process -ErrorAction Stop) -Count $MemoryCount)
    $before = Get-ProcessCpuSnapshot
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Seconds $Seconds
    $after = Get-ProcessCpuSnapshot
    [pscustomobject]@{
        Memory     = $memory
        Cpu        = @(Select-TopCpuPrograms -Before $before.Times -After $after.Times -Seconds ([math]::Max(0.5, $clock.Elapsed.TotalSeconds)) -Cores ([math]::Max(1, [Environment]::ProcessorCount)) -Count $CpuCount)
        Seconds    = $Seconds
        Unreadable = $after.Unreadable
    }
}

function Get-ServiceDetails {
    [pscustomobject]@{ Services = @(ConvertTo-ServiceDetails -Services @(Get-StoppedAutoServices)) }
}
