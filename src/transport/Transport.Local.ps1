<#
    LocalTransport: this PC, through the background jobs of PCScanner.ps1. It adds nothing of its own, so a local scan
    runs exactly as it always has.
#>

function New-LocalTransport {
    [pscustomobject]@{
        Source       = 'Local'
        ReportDir    = $script:Paths.Reports
        Open         = { New-ScanContext }
        StartCheck   = { param($Files, $Command, $Parameters) Start-BackgroundJob -Files $Files -Command $Command -Parameters $Parameters }
        GetRunningMs = { param($Job) Get-BackgroundJobRunningMs -Job $Job }
        Receive      = { param($Job) Receive-BackgroundJob -Job $Job }
        Stop         = { param($Job) Stop-BackgroundJob -Job $Job }
        Close        = { }
    }
}
