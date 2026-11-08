<#
    Shared by every collector (Start-BackgroundJob loads it first). A collector's result must survive PowerShell's
    serializer, which is what Remoting uses to bring the facts back.

    $(if ($x) { $y }) with no output is not $null but PowerShell's "automation null". In a field it looks like $null,
    but the serializer turns it into an empty object, so "$null -ne $value" becomes true and "[int]$value" throws.
    A pipeline with no output kept in a variable ($x = ... | Where-Object ...) holds the same value.
#>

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
