<#
    ALLOWLIST - security settings fixes (category 'security'). Texts: src\lang\*.json under fixes.<Id>.
    EVERY one needs your decision: risk medium, none has -BatchSafe, and the category is on the batch
    never-list (Batch.ps1), so none of them can ever run in "Fix all safe issues".
    Each has a note (fixes.<Id>.note) that says in plain words what could stop working, and -NeedsReboot
    where Windows only applies the change after a restart.
    Quick tools show them only when a card of the last scan offers them (Test-SecurityFixOffered).

      enableFirewall        Set-NetFirewallProfile -Enabled True for each profile. Not offered when a group
                            policy switches the firewall off, when another firewall is active (card = Info), or
                            when the firewall's service is stopped (the cmdlet cannot work then)
      enableUac             UAC back to the Windows default (Set-UacDefault). Restart needed
      uacDefaultPrompt      administrators are asked again (same action; EnableLUA is already on, no restart)
      disableSmb1           Disable-WindowsOptionalFeature SMB1Protocol -NoRestart. Restart needed
      enableRdpNla          Remote Desktop only with Network Level Authentication (Set-RdpNla). Not offered
                            when a group policy sets it
      removeAutoLogon       automatic sign-in off, stored password deleted unread (Remove-AutoLogon)
      disableBuiltinAdmin   Disable-BuiltinAccount -Kind Administrator / Guest: offered only when
      disableGuest          Get-BuiltinAccountBlock (Fix.Run.ps1) finds no lockout risk, and the action asks it
                            again right before it changes anything
      disableAutoRun        AutoPlay off for all drive types, all users (Set-AutoRunOff)
      openLockScreenSettings  tool: Settings > Personalisation > Lock screen (changes nothing)
#>

New-FixDefinition -Id 'enableFirewall' -Tier 'free' -Reversal reversible -CheckId 'security' -Risk medium -NeedsAdmin `
    -ExpectedMs 5000 -TimeoutMs 60000 `
    -Steps @(
        @{ Cmdlet = 'Set-NetFirewallProfile'; Parameters = @{ Name = 'Domain'; Enabled = 'True' } }
        @{ Cmdlet = 'Set-NetFirewallProfile'; Parameters = @{ Name = 'Private'; Enabled = 'True' } }
        @{ Cmdlet = 'Set-NetFirewallProfile'; Parameters = @{ Name = 'Public'; Enabled = 'True' } }
    ) `
    -OfferedFor @('secFirewallOff') -AvailableWhen { Test-SecurityFixOffered -FixId 'enableFirewall' } `
    -NoteKey 'fixes.enableFirewall.note'

New-FixDefinition -Id 'enableUac' -Tier 'free' -Reversal reversible -CheckId 'security' -Risk medium -NeedsAdmin -NeedsReboot `
    -ExpectedMs 2000 -TimeoutMs 30000 `
    -Steps @(@{ Action = 'Set-UacDefault' }) `
    -OfferedFor @('secUacOff') -AvailableWhen { Test-SecurityFixOffered -FixId 'enableUac' } `
    -NoteKey 'fixes.enableUac.note'

New-FixDefinition -Id 'uacDefaultPrompt' -Tier 'free' -Reversal reversible -CheckId 'security' -Risk medium -NeedsAdmin `
    -ExpectedMs 2000 -TimeoutMs 30000 `
    -Steps @(@{ Action = 'Set-UacDefault' }) `
    -OfferedFor @('secUacNoPrompt') -AvailableWhen { Test-SecurityFixOffered -FixId 'uacDefaultPrompt' } `
    -NoteKey 'fixes.uacDefaultPrompt.note'

New-FixDefinition -Id 'disableSmb1' -Tier 'pro' -Reversal reversible -CheckId 'security' -Risk medium -NeedsAdmin -NeedsReboot `
    -ExpectedMs 60000 -TimeoutMs 600000 `
    -Steps @(@{ Cmdlet = 'Disable-WindowsOptionalFeature'; Parameters = @{ Online = $true; FeatureName = 'SMB1Protocol'; NoRestart = $true } }) `
    -OfferedFor @('secSmb1Server', 'secSmb1Client') -AvailableWhen { Test-SecurityFixOffered -FixId 'disableSmb1' } `
    -NoteKey 'fixes.disableSmb1.note' -StillExplainKey 'fixes.disableSmb1.blocked'

New-FixDefinition -Id 'enableRdpNla' -Tier 'pro' -Reversal reversible -CheckId 'security' -Risk medium -NeedsAdmin `
    -ExpectedMs 2000 -TimeoutMs 30000 `
    -Steps @(@{ Action = 'Set-RdpNla' }) `
    -OfferedFor @('secRdpNoNla') -OfferedWhen { param($Result) -not $Result.TextArgs.policy } `
    -AvailableWhen { Test-SecurityFixOffered -FixId 'enableRdpNla' } `
    -NoteKey 'fixes.enableRdpNla.note'

New-FixDefinition -Id 'removeAutoLogon' -Tier 'pro' -Reversal removes -CheckId 'security' -Risk medium -NeedsAdmin `
    -ExpectedMs 2000 -TimeoutMs 30000 `
    -Steps @(@{ Action = 'Remove-AutoLogon' }) `
    -OfferedFor @('secAutoLogonPassword', 'secAutoLogon', 'secAutoLogonLeftover') -AvailableWhen { Test-SecurityFixOffered -FixId 'removeAutoLogon' } `
    -NoteKey 'fixes.removeAutoLogon.note'

New-FixDefinition -Id 'disableBuiltinAdmin' -Tier 'pro' -Reversal reversible -CheckId 'security' -Risk medium -NeedsAdmin `
    -ExpectedMs 3000 -TimeoutMs 60000 `
    -Steps @(@{ Action = 'Disable-BuiltinAccount'; Arguments = @{ Kind = 'Administrator' } }) `
    -OfferedFor @('secBuiltinOn') -OfferedWhen { param($Result) $Result.TextArgs.admin -and -not $Result.TextArgs.adminBlock } `
    -AvailableWhen { Test-SecurityFixOffered -FixId 'disableBuiltinAdmin' } `
    -NoteKey 'fixes.disableBuiltinAdmin.note'

New-FixDefinition -Id 'disableGuest' -Tier 'pro' -Reversal reversible -CheckId 'security' -Risk medium -NeedsAdmin `
    -ExpectedMs 3000 -TimeoutMs 60000 `
    -Steps @(@{ Action = 'Disable-BuiltinAccount'; Arguments = @{ Kind = 'Guest' } }) `
    -OfferedFor @('secBuiltinOn') -OfferedWhen { param($Result) $Result.TextArgs.guest -and -not $Result.TextArgs.guestBlock } `
    -AvailableWhen { Test-SecurityFixOffered -FixId 'disableGuest' } `
    -NoteKey 'fixes.disableGuest.note'

New-FixDefinition -Id 'disableAutoRun' -Tier 'pro' -Reversal reversible -CheckId 'security' -Risk medium -NeedsAdmin `
    -ExpectedMs 2000 -TimeoutMs 30000 `
    -Steps @(@{ Action = 'Set-AutoRunOff' }) `
    -OfferedFor @('secAutoRunOn') -AvailableWhen { Test-SecurityFixOffered -FixId 'disableAutoRun' } `
    -NoteKey 'fixes.disableAutoRun.note'

New-FixDefinition -Id 'openLockScreenSettings' -Tier 'filler' -Kind Open -CheckId 'security' -ExpectedMs 1500 -TimeoutMs 15000 `
    -Steps @(@{ Action = 'Open-SettingsPage'; Arguments = @{ Page = 'lockscreen' } }) `
    -OfferedFor @('secLockNone', 'secLockLong')
