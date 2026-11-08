. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')

function New-Endpoint { param($Name, $Flow = 'playback', $State = 1, [bool]$Default = $false, $Volume = -1, $Muted = -1)
    [pscustomobject]@{ Name = $Name; Flow = $Flow; State = $State; IsDefault = $Default; VolumePercent = $Volume; Muted = $Muted } }
function New-Consent { param($Device = 'Allow', $Apps = 'Allow', $DesktopApps = 'Allow', $Policy = $null) [pscustomobject]@{ Device = $Device; Apps = $Apps; DesktopApps = $DesktopApps; Policy = $Policy } }
function New-AudioFacts {
    param([string]$Builder = 'Running', [string]$Audio = 'Running', [object[]]$Endpoints, [object[]]$Cameras = @(), $Camera = (New-Consent), $Microphone = (New-Consent))
    if ($null -eq $Endpoints) {
        $Endpoints = @((New-Endpoint 'Speakers (Realtek)' -Default $true -Volume 30 -Muted 0), (New-Endpoint 'Microphone (Realtek)' -Flow recording -Default $true -Volume 100 -Muted 0))
    }
    [pscustomobject]@{
        Services = @([pscustomobject]@{ Name = 'AudioEndpointBuilder'; Status = $Builder; StartType = 'Automatic' }, [pscustomobject]@{ Name = 'Audiosrv'; Status = $Audio; StartType = 'Automatic' })
        Endpoints = $Endpoints; Cameras = $Cameras; Camera = $Camera; Microphone = $Microphone; Errors = @{}
    }
}
function Get-Aud { param($Facts, $Id) Get-Card (ConvertTo-AudioResults -Facts $Facts) $Id }

Describe 'Audio: services' {
    It 'both running = OK' { (Get-Aud (New-AudioFacts) 'aud-1-services').Severity | Should Be 'OK' }
    It 'Windows Audio stopped = Critical' { (Get-Aud (New-AudioFacts -Audio 'Stopped') 'aud-1-services').Severity | Should Be 'Critical' }
    It 'Audio Endpoint Builder stopped = Critical' { (Get-Aud (New-AudioFacts -Builder 'Stopped') 'aud-1-services').Severity | Should Be 'Critical' }
    It 'service states follow the language' {
        $card = Get-Aud (New-AudioFacts -Audio 'Stopped') 'aud-1-services'
        Get-ResultText $card 'details' | Should Match 'Audiosrv: stopped'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'details' | Should Match 'Audiosrv: зупинена|Audiosrv: зупинено' } finally { Set-Language -Code 'en' }
    }
}

Describe 'Audio: playback and microphone' {
    $cases = @(
        @{ Name = 'default speaker, volume 30 % = OK'; Endpoints = @((New-Endpoint 'Speakers' -Default $true -Volume 30 -Muted 0)); Id = 'aud-2-playback'; Expected = 'OK' }
        @{ Name = 'default speaker muted = Warning'; Endpoints = @((New-Endpoint 'Speakers' -Default $true -Volume 30 -Muted 1)); Id = 'aud-2-playback'; Expected = 'Warning' }
        @{ Name = 'default speaker at volume 0 = Warning'; Endpoints = @((New-Endpoint 'Speakers' -Default $true -Volume 0 -Muted 0)); Id = 'aud-2-playback'; Expected = 'Warning' }
        @{ Name = 'no active playback device = Warning'; Endpoints = @((New-Endpoint 'Speakers' -State 8)); Id = 'aud-2-playback'; Expected = 'Warning' }
        @{ Name = 'active speaker but no default = Warning'; Endpoints = @((New-Endpoint 'Speakers')); Id = 'aud-2-playback'; Expected = 'Warning' }
        @{ Name = 'active microphone = OK'; Endpoints = @((New-Endpoint 'Mic' -Flow recording -Default $true)); Id = 'aud-3-mic'; Expected = 'OK' }
        @{ Name = 'microphone only unplugged / disabled = Warning'; Endpoints = @((New-Endpoint 'Mic' -Flow recording -State 8), (New-Endpoint 'Headset' -Flow recording -State 2)); Id = 'aud-3-mic'; Expected = 'Warning' }
        @{ Name = 'no microphone at all = Info'; Endpoints = @((New-Endpoint 'Speakers' -Default $true -Volume 30 -Muted 0)); Id = 'aud-3-mic'; Expected = 'Info' }
        @{ Name = 'only "Stereo Mix" (not a microphone) = Info'; Endpoints = @((New-Endpoint 'Stereo Mix (Realtek)' -Flow recording)); Id = 'aud-3-mic'; Expected = 'Info' }
    )
    foreach ($c in $cases) {
        It $c.Name { (Get-Aud (New-AudioFacts -Endpoints $c.Endpoints) $c.Id).Severity | Should Be $c.Expected }
    }
    It 'the silent limit comes from thresholds.json (audio.silentVolumePercent = 1)' { Get-Threshold 'audio.silentVolumePercent' | Should Be 1 }
}

Describe 'Audio: camera' {
    It 'no camera = Info, not an error' { (Get-Aud (New-AudioFacts -Cameras @()) 'aud-4-camera').Severity | Should Be 'Info' }
    It 'working camera = OK' { (Get-Aud (New-AudioFacts -Cameras @([pscustomobject]@{ Name = 'HD Webcam'; Status = 'OK'; Code = 0 })) 'aud-4-camera').Severity | Should Be 'OK' }
    It 'disabled camera (code 22) = Warning "disabled"' {
        $card = Get-Aud (New-AudioFacts -Cameras @([pscustomobject]@{ Name = 'HD Webcam'; Status = 'Error'; Code = 22 })) 'aud-4-camera'
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'summary' | Should Be 'disabled in Device Manager'
    }
    It 'camera with a driver error = Warning' { (Get-Aud (New-AudioFacts -Cameras @([pscustomobject]@{ Name = 'HD Webcam'; Status = 'Error'; Code = 28 })) 'aud-4-camera').Severity | Should Be 'Warning' }
}

Describe 'Audio: privacy (explained, never changed)' {
    $cases = @(
        @{ Name = 'everything allowed = OK';                     Camera = (New-Consent); Mic = (New-Consent); Expected = 'OK' }
        @{ Name = 'camera off for the device = Warning';          Camera = (New-Consent -Device 'Deny'); Mic = (New-Consent); Expected = 'Warning' }
        @{ Name = 'camera off for apps = Warning';                Camera = (New-Consent -Apps 'Deny'); Mic = (New-Consent); Expected = 'Warning' }
        @{ Name = 'microphone off for desktop apps (Zoom) = Warning'; Camera = (New-Consent); Mic = (New-Consent -DesktopApps 'Deny'); Expected = 'Warning' }
        @{ Name = 'camera blocked by company policy = Warning';  Camera = (New-Consent -Policy 2); Mic = (New-Consent); Expected = 'Warning' }
        @{ Name = 'policy forces access ON = OK';                 Camera = (New-Consent -Policy 1); Mic = (New-Consent); Expected = 'OK' }
    )
    foreach ($c in $cases) {
        It $c.Name { (Get-Aud (New-AudioFacts -Camera $c.Camera -Microphone $c.Mic) 'aud-5-privacy').Severity | Should Be $c.Expected }
    }
    It 'the card says exactly what is switched off, in plain words' {
        $card = Get-Aud (New-AudioFacts -Camera (New-Consent -Apps 'Deny') -Microphone (New-Consent -DesktopApps 'Deny')) 'aud-5-privacy'
        Get-ResultText $card 'summary' | Should Be 'Camera: switched off for apps; Microphone: switched off for desktop apps (Zoom, Teams classic, browsers)'
    }
    It 'only the matching settings page is offered (camera blocked -> camera page)' {
        $card = Get-Aud (New-AudioFacts -Camera (New-Consent -Apps 'Deny')) 'aud-5-privacy'
        $ids = @(Get-OfferedFixes -Result $card | ForEach-Object Id)
        $ids -contains 'openCameraPrivacy' | Should Be $true
        $ids -contains 'openMicPrivacy' | Should Be $false
    }
    It 'no fix in PC Scanner can change a privacy setting: the page opener only accepts three fixed pages' {
        { Open-SettingsPage -Page 'privacy-location' } | Should Throw 'not allowed'
        { Open-SettingsPage -Page 'windowsupdate-action' } | Should Throw 'not allowed'
        @($script:FixRegistry.Values | ForEach-Object { $_.Steps } | Where-Object { $_.Cmdlet -match 'ItemProperty' -or [string]$_.Action -match 'Consent|Privacy' }).Count | Should Be 0
    }
}

Describe 'Audio fixes' {
    It '"Restart audio services" is safe and in the batch, the tools are not' {
        Test-FixBatchSafe -Fix $script:FixRegistry['restartAudio'] | Should Be $true
        foreach ($id in 'openSoundSettings', 'openCameraPrivacy', 'openMicPrivacy') { Test-FixBatchSafe -Fix $script:FixRegistry[$id] | Should Be $false }
    }
    It 'restart order: stop Audio Endpoint Builder (Windows Audio stops with it) -> start it -> start Windows Audio' {
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $script:FixRegistry['restartAudio'])) |
            Should Be 'Stop-Service -Force $true -Name AudioEndpointBuilder; Start-Service -Name AudioEndpointBuilder; Start-Service -Name Audiosrv'
    }
    It 'tools open ms-settings pages' {
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $script:FixRegistry['openSoundSettings'])) | Should Be "Open-SettingsPage -Page 'sound'"
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $script:FixRegistry['openCameraPrivacy'])) | Should Be "Open-SettingsPage -Page 'privacy-webcam'"
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $script:FixRegistry['openMicPrivacy'])) | Should Be "Open-SettingsPage -Page 'privacy-microphone'"
    }
}

Describe 'Ticket and HTML report include Performance and Audio cards - names only' {
    $perf = @(
        (New-ScanResult -Id 'perf-4-startup' -CheckId performance -Severity Warning -TextKey perfStartupMany -TextArgs @{ enabled = 16; disabled = 0; list = 'Steam, OneDrive' })
        (New-ScanResult -Id 'perf-2-ram' -CheckId performance -Severity OK -TextKey perfRamOK -TextArgs @{ total = 16.0; used = 6.0; pct = 38.0; commit = 7.0; limit = 22.0; top = 'chrome 1500 MB' })
        (New-ScanResult -Id 'aud-2-playback' -CheckId audio -Severity Warning -TextKey audSpeakerMuted -TextArgs @{ name = 'Speakers'; volume = 30; state = '@aud.muted'; list = 'Speakers'; other = 0 })
    )
    foreach ($r in $perf) { $r | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $r.CheckId -Force }
    $script:LastScan = [pscustomobject]@{ Mode = 'Quick'; Started = $script:FixedNow; Finished = $script:FixedNow; Results = $perf; Profile = 'work' }
    $script:SystemInfo = [pscustomobject]@{ Computer = $null; Windows = $null; Network = $null; Battery = $null; disks = @() }
    It '"Copy for ticket" lists the Performance and Audio problems and the OK category' {
        $ticket = Get-TicketSummary
        $ticket | Should Match '\[Performance\] Many programs start with Windows \(16\)'
        $ticket | Should Match '\[Audio, camera and microphone\] Sound is muted'
        $ticket | Should Match 'OK: Performance'
    }
    It 'the HTML report has every Performance / Audio card, with no user path or command line in its texts' {
        $html = New-HtmlReport -Language 'en'
        $html | Should Match 'Many programs start with Windows'
        $html | Should Match 'Enough free memory'
        $html | Should Match 'Sound is muted'
        $html | Should Not Match 'C:\\Users\\'
    }
    $script:LastScan = $null; $script:SystemInfo = $null
}
