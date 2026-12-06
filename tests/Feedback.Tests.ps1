. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# "Send feedback" in the top bar: opens the feedback form in the browser, nothing else.

Describe '"Send feedback" button' {
    $expected = 'https://docs.google.com/forms/d/e/1FAIpQLScabu27T_X_SnZ576Tiy42REU6wVhLsfEDHr-TPoPXLlrTvhg/viewform'

    It 'the address is the feedback form, over https' {
        $script:FeedbackUrl | Should Be $expected
        ([uri]$script:FeedbackUrl).Scheme | Should Be 'https'
        ([uri]$script:FeedbackUrl).Host | Should Be 'docs.google.com'
    }
    It 'opens exactly that address in the browser, nothing else' {
        Mock Start-Process { $script:Opened = @{ File = $FilePath; Args = $ArgumentList } }
        $script:Opened = $null
        Open-FeedbackForm
        Assert-MockCalled Start-Process -Exactly 1 -Scope It
        $script:Opened.File | Should Be $expected
        $script:Opened.Args | Should BeNullOrEmpty
    }
    It 'the button is in the top bar, between "Open logs" and "About", and the click is wired to it' {
        Add-Type -AssemblyName PresentationFramework
        $saved = $script:UI
        $script:UI = Import-Xaml -Path $script:Paths.MainXaml
        try {
            Update-UiStrings
            $bar = $script:UI.TopActions
            $index = $bar.Children.IndexOf($script:UI.FeedbackButton)
            $index | Should Be ($bar.Children.IndexOf($script:UI.OpenLogsButton) + 1)
            $bar.Children.IndexOf($script:UI.AboutButton) | Should Be ($index + 1)
            [string]$script:UI.FeedbackButton.ToolTip | Should Match '^Opens the feedback form in your browser: what works, what doesn''t, ideas\. Your versions, to type into the form if you like \(nothing is sent\): PC Scanner \d+\.\d+.* · Windows '
            @($script:UI.FeedbackButton.Content.Children)[1].Text | Should Be 'Send feedback'
        }
        finally { $script:UI = $saved }
        (Get-Command Register-UiEvents).Definition | Should Match 'FeedbackButton\.add_Click\(\{ Invoke-UiAction \{ Open-FeedbackForm \} \}\)'
    }
    It 'the texts exist in both languages' {
        Get-Text -Key 'top.feedback' | Should Be 'Send feedback'
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'top.feedback' | Should Match '^Надіслати відгук$'
            Get-Text -Key 'top.feedbackTip' -Arguments @{ versions = 'X' } | Should Match '^Відкриває форму відгуку в браузері.*\(нічого не надсилається\): X$'
            Get-Text -Key 'feedback.failedTitle' | Should Be 'Не вдалося відкрити форму відгуку'
            foreach ($key in 'failedText', 'versions', 'copyLink', 'close') { $script:Strings.ContainsKey("feedback.$key") | Should Be $true }
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe '"Send feedback": when the browser cannot be opened' {
    $expected = 'https://docs.google.com/forms/d/e/1FAIpQLScabu27T_X_SnZ576Tiy42REU6wVhLsfEDHr-TPoPXLlrTvhg/viewform'
    Mock Write-Log { }
    Mock Show-AppError { $script:AppErrors++ }
    It 'opened: $true, no message' {
        Mock Show-ConfirmDialog { $true }
        Open-FeedbackForm -Open { param($Url) $script:OpenedUrl = $Url } | Should Be $true
        $script:OpenedUrl | Should Be $expected
        Assert-MockCalled Show-ConfirmDialog -Exactly 0 -Scope It
    }
    It 'Start-Process fails (no browser, blocked): no error box, a plain message with the address to copy' {
        $script:AppErrors = 0
        $script:Seen = $null
        Mock Start-Process { throw 'Application not found' }
        Mock Show-ConfirmDialog { $script:Seen = @{ Title = $Title; Message = $Message; Command = $Command; Notes = $Notes; Confirm = $ConfirmText; Cancel = $CancelText }; $false }
        Mock Set-ClipboardText { }
        { $script:Result = Open-FeedbackForm } | Should Not Throw
        $script:Result | Should Be $false
        $script:AppErrors | Should Be 0
        $script:Seen.Title | Should Be 'The feedback form could not be opened'
        $script:Seen.Message | Should Match 'Open this address yourself'
        $script:Seen.Command | Should Be $expected
        $script:Seen.Notes[0] | Should Match '^If you like, type your versions into the form: PC Scanner '
        $script:Seen.Confirm | Should Be 'Copy the link'
        $script:Seen.Cancel | Should Be 'Close'
        Assert-MockCalled Set-ClipboardText -Exactly 0 -Scope It           # closed: nothing copied
    }
    It '"Copy the link" puts exactly the address on the clipboard' {
        Mock Show-ConfirmDialog { $true }
        Mock Set-ClipboardText { $script:Copied = $Text }
        $script:Copied = $null
        Open-FeedbackForm -Open { throw 'no browser' } | Should Be $false
        $script:Copied | Should Be $expected
    }
    It 'the clipboard is locked too: still nothing breaks' {
        Mock Show-ConfirmDialog { $true }
        Mock Set-ClipboardText { throw 'clipboard busy' }
        { Open-FeedbackForm -Open { throw 'no browser' } } | Should Not Throw
    }
    It 'the button goes through Invoke-UiAction: a failure never reaches the generic error box' {
        $script:AppErrors = 0
        Mock Start-Process { throw 'Application not found' }
        Mock Show-ConfirmDialog { $false }
        Invoke-UiAction { Open-FeedbackForm }
        $script:AppErrors | Should Be 0
    }
}

Describe '"Send feedback": versions are only shown, never sent' {
    It 'Windows version in plain words (Windows 11 reports itself as "Windows 10" in the registry)' {
        ConvertTo-WindowsVersionText -ProductName 'Windows 10 Pro' -DisplayVersion '24H2' -Build '26100' -Ubr '2033' | Should Be 'Windows 11 Pro 24H2 (26100.2033)'
        ConvertTo-WindowsVersionText -ProductName 'Windows 10 Home' -DisplayVersion '22H2' -Build '19045' -Ubr '5011' | Should Be 'Windows 10 Home 22H2 (19045.5011)'
        ConvertTo-WindowsVersionText -ProductName 'Windows Server 2022 Standard' -DisplayVersion '' -Build '20348' -Ubr '' | Should Be 'Windows Server 2022 Standard (20348)'
        ConvertTo-WindowsVersionText -ProductName '' | Should BeNullOrEmpty
    }
    It 'the text: app version and Windows version, nothing personal' {
        $text = Get-FeedbackVersionText
        $text | Should Match '^PC Scanner \d+\.\d+(\.\d+)? · Windows '
        $text | Should Not Match ([regex]::Escape($env:COMPUTERNAME))
        $text | Should Not Match ([regex]::Escape($env:USERNAME))
    }
    It 'the address stays the bare form: no version, no PC data in it' {
        Mock Start-Process { $script:Opened = $FilePath }
        Open-FeedbackForm | Should Be $true
        $script:Opened | Should Be $script:FeedbackUrl
        ([uri]$script:Opened).Query | Should BeNullOrEmpty
    }
}
