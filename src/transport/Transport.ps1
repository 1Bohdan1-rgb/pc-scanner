<#
    IScanTransport: how a scan reaches the PC it scans. Start-Scan and Step-Scan talk only to this; the checks and the
    decisions know nothing about it. LocalTransport (Transport.Local.ps1) is here; RemoteTransport and AgentTransport
    are in the remote module (src\remote\Transport.Remote.ps1, Transport.Agent.ps1), which the public edition does not have.

    A transport is an object with these members. Each one but Source and ReportDir is a scriptblock:
      Source        'Local', 'Remote' or 'Agent'
      ReportDir     a folder on the scanned PC for temporary files, or $null when it has none to offer
      Open          ()                          -> the ScanContext of this scan
      StartCheck    (Files, Command, Parameters) -> a job: .Handle.IsCompleted, .State.Started, .Submitted. Never throws, Receive reports a failure
      GetRunningMs  (Job)                       -> milliseconds it has really been running (0 while queued)
      Receive       (Job)                       -> the facts of the check
      Stop          (Job)                       -> stops a check that ran out of time
      Close         ()                          -> ends the connection; called once, when the scan is complete
#>

$script:ScanTransportMembers = @('Source', 'ReportDir', 'Open', 'StartCheck', 'GetRunningMs', 'Receive', 'Stop', 'Close')
$script:ScanTransport = $null

function Assert-ScanTransport {
    param([Parameter(Mandatory)]$Transport)
    $names = @($Transport.PSObject.Properties | ForEach-Object Name)
    $missing = @($script:ScanTransportMembers | Where-Object { $names -notcontains $_ })
    if ($missing.Count) { throw "Not a scan transport, missing: $($missing -join ', ')" }
    if ($Transport.Source -notin 'Local', 'Remote', 'Agent') { throw "Unknown transport source: $($Transport.Source)" }
    foreach ($member in @($script:ScanTransportMembers | Where-Object { $_ -notin 'Source', 'ReportDir' })) {
        if ($Transport.$member -isnot [scriptblock]) { throw "Transport member $member must be a scriptblock" }
    }
}

# The transport the next scan uses. Local unless something else was chosen.
function Get-ScanTransport {
    if (-not $script:ScanTransport) { $script:ScanTransport = New-LocalTransport }
    $script:ScanTransport
}

function Set-ScanTransport {
    param([Parameter(Mandatory)]$Transport)
    Assert-ScanTransport -Transport $Transport
    $script:ScanTransport = $Transport
}
