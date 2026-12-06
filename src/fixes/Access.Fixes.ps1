<#
    ALLOWLIST - network and access fixes (category 'access'). Texts: src\lang\*.json under fixes.<Id>.
    EVERY one needs your decision: none has -BatchSafe, and the category is on the batch never-list
    (Batch.ps1), so none of them can ever run in "Fix all safe issues". Each has a note that says in plain
    words what could stop working. Quick tools show them only when the last scan offers them.

      resetWinHttpProxy    netsh winhttp show proxy (the old setting goes into the fix output), then
                           netsh winhttp reset proxy. Offered when a WinHTTP proxy is set and either does not
                           answer or the PC is a Home PC
      resetUserProxy       the signed-in user's proxy / setup script off (Reset-UserProxy). Never when a group
                           policy sets the proxy
      reconnectDrives      opens each mapped drive whose server answers in File Explorer as the signed-in user,
                           so Windows reconnects it (Connect-MappedDrives). Nothing is deleted or mapped anew
      setNetworkPrivate    you tick the Public networks to switch to Private (Set-NetworkCategoryPrivate)
    Winsock / TCP-IP reset is in Network.Fixes.ps1 (resetNetworkStack).
#>

New-FixDefinition -Id 'resetWinHttpProxy' -Tier 'pro' -Reversal reversible -CheckId 'access' -Risk medium -NeedsAdmin `
    -ExpectedMs 3000 -TimeoutMs 30000 `
    -Steps @(
        @{ File = 'netsh.exe'; Args = @('winhttp', 'show', 'proxy') }
        @{ File = 'netsh.exe'; Args = @('winhttp', 'reset', 'proxy'); RequiresPrevious = $true }
    ) `
    -OfferedFor @('nacProxyDead', 'nacProxySet') -OfferedWhen { param($Result) $Result.TextArgs.winhttpSet } `
    -AvailableWhen { Test-FixOfferedInLastScan -FixId 'resetWinHttpProxy' } `
    -NoteKey 'fixes.resetWinHttpProxy.note'

New-FixDefinition -Id 'resetUserProxy' -Tier 'pro' -Reversal removes -CheckId 'access' -Risk medium -NeedsAdmin `
    -ExpectedMs 2000 -TimeoutMs 30000 `
    -Steps @(@{ Action = 'Reset-UserProxy' }) `
    -OfferedFor @('nacProxyDead', 'nacProxySet') -OfferedWhen { param($Result) $Result.TextArgs.userSet -and -not $Result.TextArgs.policy } `
    -AvailableWhen { Test-FixOfferedInLastScan -FixId 'resetUserProxy' } `
    -NoteKey 'fixes.resetUserProxy.note'

# Also on the OK card: the server answers, but File Explorer can still show the drive with a red cross.
New-FixDefinition -Id 'reconnectDrives' -Tier 'pro' -Reversal noUndo -CheckId 'access' -Risk low -NeedsAdmin `
    -ExpectedMs 4000 -TimeoutMs 30000 -RecheckDelayMs 2000 `
    -Steps @(@{ Action = 'Connect-MappedDrives' }) `
    -OfferedFor @('nacDrivesDown', 'nacDrivesAway', 'nacDrivesOK') -AnySeverity `
    -OfferedWhen { param($Result) -not ($Result.TextKey -eq 'nacDrivesDown' -and $Result.PSObject.Properties['Acknowledged'] -and $Result.Acknowledged) } `
    -AvailableWhen { Test-FixOfferedInLastScan -FixId 'reconnectDrives' -AnySeverity } `
    -NoteKey 'fixes.reconnectDrives.note'

New-FixDefinition -Id 'setNetworkPrivate' -Tier 'pro' -Reversal reversible -CheckId 'access' -Risk medium -NeedsAdmin `
    -ExpectedMs 3000 -TimeoutMs 30000 -NoteKey 'fixes.setNetworkPrivate.note' -Steps @() `
    -OfferedFor @('nacNetPublic') `
    -AvailableWhen { @(Get-LastPublicNetworks).Count -gt 0 -and -not (Test-FindingInLastScan -TextKey 'nacNetPublic' -Accepted) } `
    -DynamicItems {
        foreach ($network in @(Get-LastPublicNetworks | Sort-Object Alias)) {
            @{ Value = [string]$network.Index; IsChecked = $false; Text = Get-Text -Key 'fixes.setNetworkPrivate.item' -Arguments @{ name = $network.Alias } }
        }
    } `
    -StepsForItems {
        param($Chosen)
        foreach ($value in $Chosen) {
            $index = 0
            if ([int]::TryParse([string]$value, [ref]$index)) { @{ Action = 'Set-NetworkCategoryPrivate'; Arguments = @{ InterfaceIndex = $index } } }
        }
    }
