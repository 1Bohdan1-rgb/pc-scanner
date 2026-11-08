<#
    Updates, the part that goes on the network. Runs in a BACKGROUND runspace (Start-BackgroundJob), so it uses only
    built-in cmdlets and .NET. What it decides is in Update.ps1; the helper that replaces the files is Updater.ps1.

    Only GitHub's own addresses, only over TLS 1.2 or newer, and Windows checks the certificate as for any https site:
    nothing here touches that check. Every failure is an exception the caller turns into "no update", never a dialog.
#>

$script:UpdateApiHost = 'https://api.github.com'
$script:UpdateMaxZipBytes = 50MB          # the whole app is a few MB: anything far larger is not a release of it
$script:UpdateTimeoutMs = 15000

# TLS 1.2 at least, for this process. Windows PowerShell 5.1 may offer only TLS 1.0 otherwise, which GitHub refuses.
function Enable-UpdateTls {
    $protocols = [Net.ServicePointManager]::SecurityProtocol
    if ($protocols -ne [Net.SecurityProtocolType]::SystemDefault) {
        $protocols = $protocols -band -bnot ([Net.SecurityProtocolType]::Ssl3 -bor [Net.SecurityProtocolType]::Tls -bor [Net.SecurityProtocolType]::Tls11)
        $protocols = $protocols -bor [Net.SecurityProtocolType]::Tls12
        $tls13 = [Enum]::GetNames([Net.SecurityProtocolType]) -contains 'Tls13'
        if ($tls13) { $protocols = $protocols -bor [Net.SecurityProtocolType]'Tls13' }
        [Net.ServicePointManager]::SecurityProtocol = $protocols
    }
}

# The latest published release, as GitHub describes it: tag_name, assets, ... Throws when it cannot be had.
function Get-LatestRelease {
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$AppVersion)
    if ($Repo -notmatch '^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$') { throw "Not a GitHub repository: $Repo" }
    Enable-UpdateTls
    # GitHub asks every client to name itself; a generic name, nothing about this PC or its user.
    $headers = @{ 'User-Agent' = "PC-Scanner/$AppVersion"; 'Accept' = 'application/vnd.github+json'; 'X-GitHub-Api-Version' = '2022-11-28' }
    Invoke-RestMethod -Uri "$script:UpdateApiHost/repos/$Repo/releases/latest" -Headers $headers -TimeoutSec ([int]($script:UpdateTimeoutMs / 1000)) -UseBasicParsing -ErrorAction Stop
}

# Downloads the release's ZIP to $Path, reporting bytes into $Progress (a synchronized hashtable the window reads).
# Checks the size, and the SHA-256 GitHub gives for the file when it gives one. Throws on any failure, and leaves no file.
function Save-ReleaseZip {
    param(
        [Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Path, [string]$Sha256, [long]$ExpectedBytes = 0,
        [hashtable]$Progress = @{}, [string]$AppVersion = '0'
    )
    Enable-UpdateTls
    if ($ExpectedBytes -gt $script:UpdateMaxZipBytes) { throw 'The release file is too large.' }
    $request = [Net.WebRequest]::Create($Url)
    $request.Timeout = $script:UpdateTimeoutMs
    if ($request -is [Net.HttpWebRequest]) { $request.UserAgent = "PC-Scanner/$AppVersion"; $request.AllowAutoRedirect = $true }
    $response = $null; $stream = $null; $file = $null
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $response = $request.GetResponse()
        $total = if ($response.ContentLength -gt 0) { $response.ContentLength } else { $ExpectedBytes }
        if ($total -gt $script:UpdateMaxZipBytes) { throw 'The release file is too large.' }
        $Progress.Total = $total
        $Progress.Done = 0
        $stream = $response.GetResponseStream()
        $file = [IO.File]::Create($Path)
        $buffer = New-Object byte[] 65536
        while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $file.Write($buffer, 0, $read)
            [void]$sha.TransformBlock($buffer, 0, $read, $null, 0)
            $Progress.Done += $read
            if ($Progress.Done -gt $script:UpdateMaxZipBytes) { throw 'The release file is too large.' }
        }
        [void]$sha.TransformFinalBlock((New-Object byte[] 0), 0, 0)
        $actual = ([BitConverter]::ToString($sha.Hash) -replace '-', '').ToLowerInvariant()
        if ($Sha256 -and $actual -ne $Sha256.ToLowerInvariant()) { throw 'The downloaded file is not the one GitHub describes (SHA-256 differs).' }
        $file.Dispose(); $file = $null
        $actual
    }
    catch {
        if ($file) { $file.Dispose(); $file = $null }
        if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue }
        throw
    }
    finally {
        if ($file) { $file.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($response) { $response.Dispose() }
        $sha.Dispose()
    }
}
