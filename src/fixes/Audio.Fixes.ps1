<#
    ALLOWLIST - audio fixes and tools. Texts: src\lang\*.json under fixes.<Id>.
      restartAudio        safe (in "Fix all safe issues"): Audio Endpoint Builder is stopped (Windows Audio
                          and the other dependent services stop with it), then started again; the runner
                          starts the dependents that were running too.
      openSoundSettings   tool: Settings > Sound
      openCameraPrivacy   tool: Settings > Privacy > Camera
      openMicPrivacy      tool: Settings > Privacy > Microphone
    Privacy switches are never changed by PC Scanner - it only explains them and opens the right page.
#>

New-FixDefinition -Id 'restartAudio' -Tier 'free' -Reversal noUndo -CheckId 'audio' -Risk low -NeedsAdmin -BatchSafe `
    -ExpectedMs 8000 -TimeoutMs 90000 -RecheckDelayMs 2000 `
    -Steps @(
        @{ Cmdlet = 'Stop-Service'; Parameters = @{ Name = 'AudioEndpointBuilder'; Force = $true } }
        @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'AudioEndpointBuilder' } }
        @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'Audiosrv' } }
    ) `
    -OfferedFor @('audServicesStopped', 'audNoPlayback')

New-FixDefinition -Id 'openSoundSettings' -Tier 'filler' -Kind Open -CheckId 'audio' -ExpectedMs 1500 -TimeoutMs 15000 `
    -Steps @(@{ Action = 'Open-SettingsPage'; Arguments = @{ Page = 'sound' } }) `
    -OfferedFor @('audNoPlayback', 'audSpeakerMuted', 'audMicInactive')

New-FixDefinition -Id 'openCameraPrivacy' -Tier 'filler' -Kind Open -CheckId 'audio' -ExpectedMs 1500 -TimeoutMs 15000 `
    -Steps @(@{ Action = 'Open-SettingsPage'; Arguments = @{ Page = 'privacy-webcam' } }) `
    -OfferedFor @('audPrivacyBlocked') -OfferedWhen { param($Result) [bool]$Result.TextArgs.camera }

New-FixDefinition -Id 'openMicPrivacy' -Tier 'filler' -Kind Open -CheckId 'audio' -ExpectedMs 1500 -TimeoutMs 15000 `
    -Steps @(@{ Action = 'Open-SettingsPage'; Arguments = @{ Page = 'privacy-microphone' } }) `
    -OfferedFor @('audPrivacyBlocked') -OfferedWhen { param($Result) [bool]$Result.TextArgs.microphone }
