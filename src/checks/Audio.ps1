<#
    REAL check: Audio, camera and microphone. Read-only. Facts: Get-AudioFacts (Audio.Collect.ps1).
      aud-1-services   Windows Audio + Audio Endpoint Builder: Critical if one is not running
      aud-2-playback   no active / default playback device = Warning; default muted or volume below
                       audio.silentVolumePercent (1) = Warning
      aud-3-mic        no microphone at all = Info; microphones exist but none active = Warning
      aud-4-camera     no camera = Info; a camera that is disabled or has a driver error = Warning
      aud-5-privacy    camera / microphone access switched off (for the device, apps, desktop apps or by
                       company policy) = Warning - only explained, never changed by PC Scanner
#>

$script:AudioLimits = @{ SilentPercent = Get-Threshold 'audio.silentVolumePercent' }

$script:AudioCommands = @{
    Services = 'Get-Service AudioEndpointBuilder, Audiosrv | Select-Object Name, Status, StartType'
    Devices  = "Get-CimInstance Win32_SoundDevice | Select-Object Name, Status; Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture'"
    Camera   = 'Get-PnpDevice -Class Camera, Image -PresentOnly | Select-Object FriendlyName, Status, ConfigManagerErrorCode'
    Privacy  = "Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone' | Select-Object Value"
}

# Recording endpoints that are not microphones (they record what the PC plays).
$script:LoopbackNames = 'Stereo Mix|What U Hear|Wave Out Mix|Loopback|Stereomix'

# Which privacy switches block camera / microphone: 'camera:device', 'microphone:apps', ...
function Get-PrivacyBlocks {
    param($Camera, $Microphone)
    foreach ($pair in @(@{ Name = 'camera'; Consent = $Camera }, @{ Name = 'microphone'; Consent = $Microphone })) {
        $c = $pair.Consent
        if (-not $c) { continue }
        if ($c.Policy -eq 2) { "$($pair.Name):policy" }
        if ($c.Device -eq 'Deny') { "$($pair.Name):device" }
        if ($c.Apps -eq 'Deny') { "$($pair.Name):apps" }
        if ($c.DesktopApps -eq 'Deny') { "$($pair.Name):desktopApps" }
    }
}

# "Camera: switched off for all apps; Microphone: ..." in the current language.
function Format-PrivacyBlocks {
    param([string[]]$Blocks)
    $groups = $Blocks | Group-Object { $_.Split(':')[0] }
    @(foreach ($g in $groups) {
            '{0}: {1}' -f (Get-Text -Key "aud.device.$($g.Name)"), ((@($g.Group | ForEach-Object { Get-Text -Key "aud.block.$($_.Split(':')[1])" })) -join ', ')
        }) -join '; '
}

# "AudioEndpointBuilder: running, Audiosrv: stopped" in the current language.
$script:AudioShownServices = @()
function Format-AudioServices {
    (@($script:AudioShownServices | ForEach-Object { '{0}: {1}' -f $_.Name, (Format-Text -Text '{s}' -Arguments @{ s = (Get-TextRef -Prefix 'wu.status' -Value $_.Status) }) }) -join ', ')
}

# "Microphone (Realtek) (active), Headset (unplugged)" in the current language.
$script:AudioShownMics = @()
function Format-MicList {
    $mics = @($script:AudioShownMics)
    if (-not $mics.Count) { return Get-Text -Key 'aud.none' }
    (@($mics | ForEach-Object { '{0} ({1})' -f $_.Name, (Get-Text -Key "aud.state.$($_.State)") }) -join ', ')
}

function ConvertTo-AudioResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:AudioCommands
    $new = { param($Id, $Severity, $Key, $Command, $TextArgs = @{}) New-ScanResult -Id $Id -CheckId 'audio' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs }
    $none = '@aud.none'

    # 1. services
    # a service Windows could not tell about (Get-Service failed: 'Missing', empty) is not "stopped": not checked
    $known = @($Facts.Services | Where-Object { [string]$_.Status -and [string]$_.Status -ne 'Missing' })
    $stopped = @($known | Where-Object { $_.Status -ne 'Running' })
    $unread = @($Facts.Services | Where-Object { -not [string]$_.Status -or [string]$_.Status -eq 'Missing' })
    $script:AudioShownServices = @($Facts.Services)
    $serviceList = [scriptblock]::Create('Format-AudioServices')      # states follow the language
    if (-not $stopped.Count -and $unread.Count) {
        New-CheckFailedResult -CheckId 'audio' -Id 'aud-1-error' -PartKey 'aud.part.services' -Message '@aud.unreadable.services' -Command $cmd.Services
    }
    elseif ($stopped.Count) {
        New-ScanResult -Id 'aud-1-services' -CheckId 'audio' -Severity Critical -TextKey 'audServicesStopped' -Command $cmd.Services `
            -TextArgs @{ list = $serviceList; stopped = (@($stopped | ForEach-Object Name) -join ', ') } `
            -Evidence @($stopped | ForEach-Object { [pscustomobject]@{ Type = 'service'; Name = [string]$_.Name } })
    }
    else { & $new 'aud-1-services' 'OK' 'audServicesOK' $cmd.Services @{ list = $serviceList } }

    # 2. playback, 3. microphone
    if ($Facts.Errors['devices']) {
        New-CheckFailedResult -CheckId 'audio' -Id 'aud-2-error' -PartKey 'aud.part.devices' -Message $Facts.Errors['devices'] -Command $cmd.Devices
    }
    else {
        $playback = @($Facts.Endpoints | Where-Object { $_.Flow -eq 'playback' })
        $activePlayback = @($playback | Where-Object { $_.State -eq 1 })
        $speaker = @($activePlayback | Where-Object { $_.IsDefault })[0]
        $playArgs = @{
            name   = $(if ($speaker) { $speaker.Name } else { $none })
            # not readable: "unknown" in words, never "?%"
            volume = $(if ($speaker -and $null -ne $speaker.VolumePercent -and $speaker.VolumePercent -ge 0) { [scriptblock]::Create("Get-Text -Key 'aud.volumeValue' -Arguments @{ n = $([double]$speaker.VolumePercent) }") } else { '@aud.volumeUnknown' })
            list   = $(if ($activePlayback.Count) { (@($activePlayback | ForEach-Object Name) -join ', ') } else { $none })
            other  = @($playback).Count - $activePlayback.Count
        }
        if (-not $speaker) { & $new 'aud-2-playback' 'Warning' 'audNoPlayback' $cmd.Devices $playArgs }
        elseif ($speaker.Muted -eq 1 -or ($speaker.VolumePercent -ge 0 -and $speaker.VolumePercent -lt $script:AudioLimits.SilentPercent)) {
            $playArgs.state = $(if ($speaker.Muted -eq 1) { '@aud.muted' } else { '@aud.volumeZero' })
            & $new 'aud-2-playback' 'Warning' 'audSpeakerMuted' $cmd.Devices $playArgs
        }
        else { & $new 'aud-2-playback' 'OK' 'audPlaybackOK' $cmd.Devices $playArgs }

        $mics = @($Facts.Endpoints | Where-Object { $_.Flow -eq 'recording' -and $_.Name -notmatch $script:LoopbackNames })
        $activeMics = @($mics | Where-Object { $_.State -eq 1 })
        $defaultMic = @($activeMics | Where-Object { $_.IsDefault })[0]
        if (-not $defaultMic) { $defaultMic = $activeMics | Select-Object -First 1 }
        $script:AudioShownMics = $mics
        $micArgs = @{
            name = $(if ($defaultMic) { $defaultMic.Name } else { $none })
            list = [scriptblock]::Create('Format-MicList')        # states follow the language
        }
        if (-not $mics.Count) { & $new 'aud-3-mic' 'Info' 'audNoMic' $cmd.Devices $micArgs }
        elseif (-not $activeMics.Count) { & $new 'aud-3-mic' 'Warning' 'audMicInactive' $cmd.Devices $micArgs }
        else { & $new 'aud-3-mic' 'OK' 'audMicOK' $cmd.Devices $micArgs }
    }

    # 4. camera
    if ($Facts.Errors['camera']) {
        New-CheckFailedResult -CheckId 'audio' -Id 'aud-4-error' -PartKey 'aud.part.camera' -Message $Facts.Errors['camera'] -Command $cmd.Camera
    }
    elseif (-not @($Facts.Cameras).Count) { & $new 'aud-4-camera' 'Info' 'audNoCamera' $cmd.Camera }
    else {
        $broken = @($Facts.Cameras | Where-Object { $_.Code -ne 0 -or $_.Status -notin 'OK', '' })
        if ($broken.Count) {
            $first = $broken[0]
            & $new 'aud-4-camera' 'Warning' 'audCameraProblem' $cmd.Camera @{
                name    = $first.Name
                problem = $(if ($first.Code -eq 22) { '@aud.cameraDisabled' } else { Get-Text -Key 'aud.cameraError' -Arguments @{ code = $first.Code } })
                count   = $broken.Count
            }
        }
        else { & $new 'aud-4-camera' 'OK' 'audCameraOK' $cmd.Camera @{ list = (@($Facts.Cameras | ForEach-Object Name) -join ', ') } }
    }

    # 5. privacy (explained only - PC Scanner never changes these switches)
    if ($Facts.Errors['privacy']) {
        New-CheckFailedResult -CheckId 'audio' -Id 'aud-5-error' -PartKey 'aud.part.privacy' -Message $Facts.Errors['privacy'] -Command $cmd.Privacy
    }
    else {
        $blocks = @(Get-PrivacyBlocks -Camera $Facts.Camera -Microphone $Facts.Microphone)
        if ($blocks.Count) {
            & $new 'aud-5-privacy' 'Warning' 'audPrivacyBlocked' $cmd.Privacy @{
                blocks      = [scriptblock]::Create("Format-PrivacyBlocks -Blocks '{0}'" -f ($blocks -join "','"))
                camera      = [bool](@($blocks | Where-Object { $_ -like 'camera:*' }).Count)
                microphone  = [bool](@($blocks | Where-Object { $_ -like 'microphone:*' }).Count)
                policy      = [bool](@($blocks | Where-Object { $_ -like '*:policy' }).Count)
            }
        }
        else { & $new 'aud-5-privacy' 'OK' 'audPrivacyOK' $cmd.Privacy }
    }
}
