<#
    Shared by every collector (Start-BackgroundJob loads it first). A collector's result must survive PowerShell's
    serializer, which is what Remoting uses to bring the facts back.

    $(if ($x) { $y }) with no output is not $null but PowerShell's "automation null". In a field it looks like $null,
    but the serializer turns it into an empty object, so "$null -ne $value" becomes true and "[int]$value" throws.
    A pipeline with no output kept in a variable ($x = ... | Where-Object ...) holds the same value.
#>

# The code of a script file as text, WITHOUT the Authenticode signature block a signed release puts at its end. Where
# code is put together from the text of several files (a background job, a fix step's own process, the agent, a remote
# check), a signature block in the middle would be followed by more code - and PowerShell refuses to run "executable
# script code found in signature block". Only a whole block - "# SIG # Begin signature block", comment lines, "# SIG #
# End signature block" - right at the end goes; nothing else is changed. The signature is checked where it matters:
# when the release is installed or updated (src\update\Update.Verify.ps1).
$script:ScriptSignaturePattern = '\r?\n# SIG # Begin signature block\r?\n(?:# [^\r\n]*\r?\n)*?# SIG # End signature block\s*\z'
function ConvertTo-UnsignedScript {
    param([AllowEmptyString()][string]$Text)
    [regex]::Replace([string]$Text, $script:ScriptSignaturePattern, '')
}

function Read-ScriptCode {
    param([Parameter(Mandatory)][string]$Path)
    ConvertTo-UnsignedScript -Text (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop)
}

# Field = Get-ValueOrNull $(if ($x) { $y }): a real $null when the expression gave nothing, otherwise its value.
function Get-ValueOrNull {
    param($Value)
    if ($null -eq $Value) { return $null }
    $Value
}

# Facts that came through the serializer. An empty value arrives as an object with no properties: it was nothing, so
# it becomes $null again. The safety net for what Get-ValueOrNull cannot see, such as a branch no test PC has taken.
function Repair-Facts {
    param($Node, [int]$Depth = 0)
    if ($null -eq $Node -or $Depth -gt 12 -or $Node -is [string] -or $Node -is [ValueType]) { return }
    $isEmpty = { param($Value) $null -ne $Value -and $Value -is [Management.Automation.PSCustomObject] -and -not @($Value.PSObject.Properties).Count }
    if ($Node -is [Collections.IDictionary]) {
        foreach ($key in @($Node.Keys)) {
            if (& $isEmpty $Node[$key]) { $Node[$key] = $null } else { Repair-Facts -Node $Node[$key] -Depth ($Depth + 1) }
        }
        return
    }
    if ($Node -is [Collections.IEnumerable]) { foreach ($item in $Node) { Repair-Facts -Node $item -Depth ($Depth + 1) }; return }
    foreach ($property in @($Node.PSObject.Properties | Where-Object { $_.MemberType -eq 'NoteProperty' })) {
        if (& $isEmpty $property.Value) { $property.Value = $null } else { Repair-Facts -Node $property.Value -Depth ($Depth + 1) }
    }
}
