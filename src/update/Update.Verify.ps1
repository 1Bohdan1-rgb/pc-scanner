<#
    Updates, the checks a new version must pass before it is installed. Used in two places, so it uses only built-in
    cmdlets and .NET:
      - the BACKGROUND download (Update.Fetch.ps1, Save-VerifiedUpdate), while PC Scanner is still open: a failure is
        shown in the banner and nothing is changed;
      - the helper (Updater.ps1), from its copy in %TEMP%: the signatures once more, right before the files are copied.

      SHA-256    the downloaded ZIP against the checksum the release gives. Always on: no checksum, or another one = stop
      unpacking  entry by entry, refusing any path that leaves the folder ("zip slip")
      signature  Authenticode of every script and program in the update. thresholds.json update.enforceSignature:
                 true = one that is not "Valid" stops it; false = the result is only written to the log
      signer     with enforceSignature = true and update.expectedCertThumbprint set: a valid signature by any other
                 certificate stops it too. Thumbprint empty = any valid signature (the caller logs that)
#>

# Files that can carry an Authenticode signature and run as code. Texts, pictures and settings cannot be signed.
$script:UpdateSignedExtensions = @('.ps1', '.psm1', '.psd1', '.ps1xml', '.exe', '.dll')

# The SHA-256 of a file, lower case.
function Get-FileSha256 {
    param([Parameter(Mandatory)][string]$Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($Path)
    try { ([BitConverter]::ToString($sha.ComputeHash($stream)) -replace '-', '').ToLowerInvariant() }
    finally { $stream.Dispose(); $sha.Dispose() }
}

# Throws unless $Expected is a SHA-256 and the file has it. The messages start with [nohash] / [hash], which the
# window turns into its text (Get-UpdateFailureKey).
function Assert-UpdateHash {
    param([Parameter(Mandatory)][string]$Path, [string]$Expected)
    if ($Expected -notmatch '^[0-9a-fA-F]{64}$') { throw '[nohash] The release gives no SHA-256 for its file: it cannot be checked.' }
    $actual = Get-FileSha256 -Path $Path
    if ($actual -ne $Expected.ToLowerInvariant()) { throw "[hash] The downloaded file is not the one the release describes (SHA-256 $actual, expected $($Expected.ToLowerInvariant()))." }
    $actual
}

# Unpacks entry by entry, refusing any path that would land outside $Destination (a "zip slip").
function Expand-UpdateZip {
    param([Parameter(Mandatory)][string]$Zip, [Parameter(Mandatory)][string]$Destination)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $root = [IO.Path]::GetFullPath($Destination).TrimEnd('\') + '\'
    [void][IO.Directory]::CreateDirectory($root)
    $archive = [IO.Compression.ZipFile]::OpenRead($Zip)
    try {
        foreach ($entry in $archive.Entries) {
            $target = [IO.Path]::GetFullPath((Join-Path $root $entry.FullName))
            if (-not $target.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw "The ZIP has a path outside its folder: $($entry.FullName)" }
            if ($entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')) { [void][IO.Directory]::CreateDirectory($target); continue }
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
        }
    }
    finally { $archive.Dispose() }
}

# The folder that holds the program: the top of the ZIP, or the one folder in it.
function Find-UpdateSource {
    param([Parameter(Mandatory)][string]$Folder)
    if (Test-Path -LiteralPath (Join-Path $Folder 'src\PCScanner.ps1') -PathType Leaf) { return $Folder }
    $inside = @(Get-ChildItem -LiteralPath $Folder -Directory -Force)
    if ($inside.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $inside[0].FullName 'src\PCScanner.ps1') -PathType Leaf)) { return $inside[0].FullName }
    throw 'The ZIP does not hold PC Scanner (no src\PCScanner.ps1).'
}

# "aa bb cc ..." -> "AABBCC...": no white space (also no-break and invisible marks), upper case. The same rule as
# ConvertTo-CertThumbprint in PCScanner.ps1.
function ConvertTo-UpdateThumbprint {
    param([string]$Text)
    if (-not $Text) { return '' }
    ($Text -replace '[\s\u00A0\u200B-\u200F\u202A-\u202E\u2060\uFEFF]', '').ToUpperInvariant()
}

# The Authenticode signature of one file: Status as text (Valid, NotSigned, HashMismatch, NotTrusted, UnknownError,
# ...) and the signer certificate's Thumbprint (empty when there is none).
function Get-UpdateSignatureInfo {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
        $thumbprint = if ($signature.SignerCertificate) { [string]$signature.SignerCertificate.Thumbprint } else { '' }
        [pscustomobject]@{ Status = [string]$signature.Status; Thumbprint = $thumbprint }
    }
    catch { [pscustomobject]@{ Status = 'UnknownError'; Thumbprint = '' } }
}

# Every script and program in $Folder, and its signature. A file passes when its signature is Valid and - with
# -Thumbprint - made with that certificate. -Enforce: one that does not pass (or none at all to check) throws, and
# nothing may be installed: "[signer] ..." when every such file is validly signed by another certificate, else
# "[signature] ...". Without -Enforce it only reports.
function Test-UpdateSignatures {
    param([Parameter(Mandatory)][string]$Folder, [switch]$Enforce, [string]$Thumbprint)
    $expected = ConvertTo-UpdateThumbprint -Text $Thumbprint
    $root = [IO.Path]::GetFullPath($Folder).TrimEnd('\')
    $files = @(Get-ChildItem -LiteralPath $root -Recurse -File -Force | Where-Object { $script:UpdateSignedExtensions -contains $_.Extension.ToLowerInvariant() })
    $invalid = New-Object Collections.Generic.List[string]
    $otherSigner = 0
    foreach ($file in $files) {
        $info = Get-UpdateSignatureInfo -Path $file.FullName
        $relative = $file.FullName.Substring($root.Length + 1)
        if ($info.Status -ne 'Valid') { $invalid.Add(('{0} ({1})' -f $relative, $info.Status)) }
        elseif ($expected -and (ConvertTo-UpdateThumbprint -Text $info.Thumbprint) -ne $expected) {
            $invalid.Add(('{0} (Valid, another signer {1})' -f $relative, $info.Thumbprint))
            $otherSigner++
        }
    }
    $report = [pscustomobject]@{
        Checked = $files.Count; Valid = $files.Count - $invalid.Count; Invalid = $invalid.ToArray(); Enforced = [bool]$Enforce
        Pinned = [bool]$expected
    }
    if ($Enforce -and ($files.Count -eq 0 -or $invalid.Count -gt 0)) {
        $list = (@($invalid | Select-Object -First 5) -join ', ')
        if ($invalid.Count -gt 0 -and $otherSigner -eq $invalid.Count) {
            throw "[signer] $($invalid.Count) of $($files.Count) files in the update are signed with another certificate, not $expected`: $list"
        }
        throw "[signature] $($invalid.Count) of $($files.Count) files in the update have no valid signature: $list"
    }
    $report
}
