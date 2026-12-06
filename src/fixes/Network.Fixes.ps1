<#
    ALLOWLIST - network fixes. Only what is defined here can ever be run.
    Texts: src\lang\*.json under fixes.<Id> (title, short, what).

      -CheckId      check that is re-run afterwards to see whether it helped
      -OfferedFor   result TextKeys whose cards show this fix (only on LIVE cards with a problem)
      -Steps        executables + fixed arguments; '{adapter}' = the active adapter's name,
                    taken from the latest network facts (dropped if unknown = all adapters)
#>

New-FixDefinition -Id 'flushDns' -Tier 'free' -Reversal deletes -CheckId 'network' -Risk low -NeedsAdmin -BatchSafe `
    -ExpectedMs 1500 -TimeoutMs 15000 `
    -Steps @(@{ File = 'ipconfig.exe'; Args = @('/flushdns') }) `
    -OfferedFor @('netDnsBroken', 'netDnsUnconfirmed', 'netDnsNoInternet')

New-FixDefinition -Id 'renewIp' -Tier 'free' -Reversal noUndo -CheckId 'network' -Risk medium -NeedsAdmin -MayDropNetwork `
    -ExpectedMs 8000 -TimeoutMs 60000 -RecheckDelayMs 3000 `
    -Steps @(
        @{ File = 'ipconfig.exe'; Args = @('/release', '{adapter}') }
        @{ File = 'ipconfig.exe'; Args = @('/renew', '{adapter}') }
    ) `
    -OfferedFor @('netIpApipa', 'netIpNoGateway', 'netGatewayDown', 'netInternetDown', 'netDnsBroken')

# The classic 2nd line step when everything looks fine but nothing connects. Needs your decision: the network
# drops, and Windows only finishes the reset after a restart. Never in "Fix all safe issues" (BatchNeverFixes).
#   netsh winsock reset   Winsock catalogue back to the Windows default (removes third-party network add-ons, LSPs)
#   netsh int ip reset    TCP/IP settings back to the Windows default (static addresses may be lost)
New-FixDefinition -Id 'resetNetworkStack' -Tier 'pro' -Reversal removes -CheckId 'network' -Risk medium -NeedsAdmin -NeedsReboot -MayDropNetwork `
    -ExpectedMs 8000 -TimeoutMs 60000 `
    -Steps @(
        @{ File = 'netsh.exe'; Args = @('winsock', 'reset') }
        @{ File = 'netsh.exe'; Args = @('int', 'ip', 'reset') }
    ) `
    -OfferedFor @('netInternetDown', 'netDnsBroken', 'netGatewayDown') `
    -NoteKey 'fixes.resetNetworkStack.note' -StillExplainKey 'fixes.resetNetworkStack.restart'
