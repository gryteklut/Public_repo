#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WauConfigDeployer.Layers.ps1')
    . (Join-Path $root 'Shared/WauConfigDeployer.SimplisticToast.ps1')
    . (Join-Path $root 'Shared/WauConfigDeployer.SilentUninstall.ps1')
    . (Join-Path $root 'Shared/WauConfigDeployer.Notify.ps1')
    $script:Root = $root
    $script:SampleList = @'
Name                           Id                                                                 Version      Source
------------------------------------------------------------------------------------------------------------------------
WinRAR 7.01 (64-bit)           RARLab.WinRAR                                                      7.01.0        winget
7-Zip 24.08 (x64)              7zip.7zip                                                          24.08         winget
Adobe Acrobat (64-bit)         Adobe.Acrobat.Reader.64-bit                                        24.005.20320  winget
Adobe Acrobat                  MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw     24.005.20320
Adobe Express Photos           Adobe.ExpressPhotos                                                6.6.2         winget
'@
}

Describe 'UI watcher' {
    It 'ignores Notepad editing removal_list.json' {
        Test-WauConfigDeployerUninstallerWindow -ProcessName 'notepad' -MainWindowTitle 'removal_list.json - Notepad' | Should -BeFalse
        Test-WauConfigDeployerUninstallerWindow -ProcessName 'Notepad' -MainWindowTitle 'removal_list.json' | Should -BeFalse
    }

    It 'detects helper uninstall UI' {
        Test-WauConfigDeployerUninstallerWindow -ProcessName 'helper' -MainWindowTitle 'Uninstall' | Should -BeTrue
    }

    It 'does not treat an unrelated editor window as uninstall UI' {
        Test-WauConfigDeployerUninstallerWindow -ProcessName 'code' -MainWindowTitle 'removal_list.json - Visual Studio Code' | Should -BeFalse
    }
}

Describe 'MSIX / Store identity' {
    It 'parses Store Acrobat Reader product and Appx names' {
        Test-WauConfigDeployerStoreProductId -Id 'XPDP273C0XHQH2' | Should -BeTrue
        Get-WauConfigDeployerKnownStoreAppxName -Id 'XPDP273C0XHQH2' | Should -Be 'AdobeAcrobatReaderCoreApp'
        Get-WauConfigDeployerKnownStoreAppxName -Id 'Adobe.ExpressPhotos' | Should -Be 'AdobeSystemsIncorporated.AdobePhotoshopExpress'
        Get-WauConfigDeployerKnownStoreAppxName -Id '9WZDNCRFJ27N' | Should -Be 'AdobeSystemsIncorporated.AdobePhotoshopExpress'
    }

    It 'parses truncated and full Adobe Reader MSIX winget ids' {
        $full = ConvertFrom-WauConfigDeployerMsixPackageId -Id 'MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw'
        $full.Name | Should -Be 'AdobeAcrobatReaderCoreApp'
        $full.PackageFamilyName | Should -Be 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw'
        Test-WauConfigDeployerMsixWingetId -Id 'MSIX\AdobeAcrobatReaderCoreAp...' | Should -BeTrue
        Get-WauConfigDeployerKnownStoreAppxName -Id 'MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw' | Should -Be 'AdobeAcrobatReaderCoreApp'
    }
}

Describe 'winget list name search' {
    It 'returns every Adobe Acrobat match including MSIX, not only the first hit' {
        $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $script:SampleList)
        $rows.Count | Should -BeGreaterThan 3
        $hits = @(Find-WauConfigDeployerWingetListMatches -Query 'Adobe Acrobat' -Packages $rows)
        $ids = @($hits | ForEach-Object { $_.Id })
        $ids | Should -Contain 'Adobe.Acrobat.Reader.64-bit'
        $ids | Should -Contain 'MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw'
        $hits.Count | Should -Be 2
    }

    It 'matches rarlab.winrar id case-insensitively when the list shows the winget id' {
        $rows = @(
            [pscustomobject]@{ Name = 'rarlab.winrar'; Id = 'rarlab.winrar'; Version = '7.01'; Source = 'winget'; Line = 'rarlab.winrar rarlab.winrar' },
            [pscustomobject]@{ Name = 'WinRAR 7.01 (64-bit)'; Id = 'RARLab.WinRAR'; Version = '7.01'; Source = 'winget'; Line = 'WinRAR 7.01 (64-bit) RARLab.WinRAR' }
        )
        $idHits = @(Find-WauConfigDeployerWingetListMatches -Query 'RARLab.WinRAR' -Packages $rows)
        @($idHits | ForEach-Object { $_.Id }) | Should -Contain 'rarlab.winrar'
        @($idHits | ForEach-Object { $_.Id }) | Should -Contain 'RARLab.WinRAR'
        Test-WauConfigDeployerPackageIdEquals -Left 'RARLab.WinRAR' -Right 'rarlab.winrar' | Should -BeTrue
    }

    It 'matches Store/MSIX Acrobat Reader by AdobeAcrobatReaderCoreAp substring' {
        $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $script:SampleList)
        $hits = @(Find-WauConfigDeployerWingetListMatches -Query 'AdobeAcrobatReaderCoreAp' -Packages $rows)
        @($hits | ForEach-Object { $_.Id }) | Should -Contain 'MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw'
        $truncated = @(ConvertFrom-WauConfigDeployerWingetListText -Text @'
Name                           Id                                                                 Version      Source
------------------------------------------------------------------------------------------------------------------------
Adobe Acrobat                  MSIX\AdobeAcrobatReaderCoreAp...                                    24.005.20320
'@)
        $truncHits = @(Find-WauConfigDeployerWingetListMatches -Query 'AdobeAcrobatReaderCoreAp' -Packages $truncated)
        $truncHits.Count | Should -Be 1
        $truncHits[0].Id | Should -Match 'AdobeAcrobatReaderCoreAp'
    }

    It 'finds Adobe Express Photos by display name and keeps App Installer unmatched' {
        $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $script:SampleList)
        $hits = @(Find-WauConfigDeployerWingetListMatches -Query 'Express Photos' -Packages $rows)
        $hits.Count | Should -Be 1
        $hits[0].Id | Should -Be 'Adobe.ExpressPhotos'
        $appInstaller = @(Find-WauConfigDeployerWingetListMatches -Query 'Express Photos' -Packages @(
                [pscustomobject]@{ Name = 'App Installer'; Id = 'Microsoft.AppInstaller'; Version = '1.0'; Source = 'winget'; Line = 'App Installer Microsoft.AppInstaller' }
            ))
        $appInstaller.Count | Should -Be 0
    }

    It 'finds WinRAR by display name' {
        $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $script:SampleList)
        $hits = @(Find-WauConfigDeployerWingetListMatches -Query 'WinRAR' -Packages $rows)
        $hits.Count | Should -Be 1
        $hits[0].Id | Should -Be 'RARLab.WinRAR'
    }

    It 'unescapes Notepad++ displayNameMatch for list search' {
        ConvertFrom-WauConfigDeployerDisplayNameQuery -DisplayNameMatch 'Notepad\+\+' | Should -Be 'Notepad++'
    }
}

Describe 'SYSTEM winget path candidates' {
    It 'includes the machine App Installer WindowsApps location' {
        $src = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.SilentUninstall.ps1') -Raw
        $src | Should -Match "Filter 'Microsoft\.DesktopAppInstaller_\*'"
        $src | Should -Match 'WindowsApps'
        $src | Should -Not -Match 'DesktopAppInstaller_\*_x64__'
        $c = @(Get-WauConfigDeployerWingetCandidatePaths)
        # Linux CI has no WindowsApps; when candidates exist they must be under machine WindowsApps.
        @($c | Where-Object { $_ -and $_ -notmatch '(?i)WindowsApps.*(DesktopAppInstaller|winget\.exe|AppInstallerCLI)' }).Count | Should -Be 0
    }

    It 'does not include user-profile winget candidates' {
        $c = @(Get-WauConfigDeployerWingetCandidatePaths)
        @($c | Where-Object { $_ -match '(?i)(\\Users\\|LOCALAPPDATA|AppData\\Local\\Microsoft\\WindowsApps)' }).Count | Should -Be 0
    }

    It 'accepts a Microsoft-signed App Installer winget path' {
        $prev = $env:ProgramFiles
        $env:ProgramFiles = 'C:\Program Files'
        $path = 'C:\Program Files\WindowsApps\Microsoft.DesktopAppInstaller_1.0.0.0_x64__8wekyb3d8bbwe\winget.exe'
        Mock Test-Path { $true }
        Mock Get-WauConfigDeployerWingetSignature {
            [pscustomobject]@{
                Status            = 'Valid'
                SignerCertificate = [pscustomobject]@{ Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' }
            }
        }
        try {
            $trust = Test-WauConfigDeployerTrustedWingetBinary -Path $path
            $trust.Ok | Should -BeTrue
        }
        finally { $env:ProgramFiles = $prev }
    }

    It 'rejects a winget path outside the machine App Installer folder' {
        $prev = $env:ProgramFiles
        $env:ProgramFiles = 'C:\Program Files'
        $path = 'C:\Users\Public\winget.exe'
        Mock Test-Path { $true }
        try {
            $trust = Test-WauConfigDeployerTrustedWingetBinary -Path $path
            $trust.Ok | Should -BeFalse
            $trust.Reason | Should -Match 'DesktopAppInstaller'
        }
        finally { $env:ProgramFiles = $prev }
    }

    It 'rejects an App Installer winget path whose signature is not Microsoft' {
        $prev = $env:ProgramFiles
        $env:ProgramFiles = 'C:\Program Files'
        $path = 'C:\Program Files\WindowsApps\Microsoft.DesktopAppInstaller_1.0.0.0_x64__8wekyb3d8bbwe\winget.exe'
        Mock Test-Path { $true }
        Mock Get-WauConfigDeployerWingetSignature {
            [pscustomobject]@{
                Status            = 'Valid'
                SignerCertificate = [pscustomobject]@{ Subject = 'CN=Contoso, O=Contoso Ltd' }
            }
        }
        try {
            $trust = Test-WauConfigDeployerTrustedWingetBinary -Path $path
            $trust.Ok | Should -BeFalse
            $trust.Reason | Should -Match 'signature'
        }
        finally { $env:ProgramFiles = $prev }
    }

    It 'skips untrusted winget candidates and returns the first trusted path' {
        $prev = $env:ProgramFiles
        $env:ProgramFiles = 'C:\Program Files'
        $bad = 'C:\Users\Public\winget.exe'
        $good = 'C:\Program Files\WindowsApps\Microsoft.DesktopAppInstaller_1.0.0.0_x64__8wekyb3d8bbwe\winget.exe'
        Mock Get-WauConfigDeployerWingetCandidatePaths { @($bad, $good) }
        Mock Get-Command { $null } -ParameterFilter { $Name -eq 'winget.exe' }
        Mock Test-Path { $true }
        Mock Get-WauConfigDeployerWingetSignature {
            [pscustomobject]@{
                Status            = 'Valid'
                SignerCertificate = [pscustomobject]@{ Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' }
            }
        }
        try {
            Get-WauConfigDeployerWingetPath 3>$null | Should -Be $good
        }
        finally { $env:ProgramFiles = $prev }
    }

    It 'returns no winget path when every candidate fails verification' {
        $prev = $env:ProgramFiles
        $env:ProgramFiles = 'C:\Program Files'
        $bad = 'C:\Users\Public\winget.exe'
        Mock Get-WauConfigDeployerWingetCandidatePaths { @($bad) }
        Mock Get-Command { $null } -ParameterFilter { $Name -eq 'winget.exe' }
        Mock Test-Path { $true }
        try {
            Get-WauConfigDeployerWingetPath 3>$null | Should -BeNullOrEmpty
        }
        finally { $env:ProgramFiles = $prev }
    }
}

Describe 'Removal presence and product keys' {
    It 'treats empty ARP, Appx, and winget fixtures as not installed' {
        $left = @(Get-WauConfigDeployerRemainingInstalls -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @())
        $left.Count | Should -Be 0
    }

    It 'detects WinRAR from ARP or winget list' {
        $arp = @([pscustomobject]@{ DisplayName = 'WinRAR 7.01 (64-bit)' })
        $arpLeft = @(Get-WauConfigDeployerRemainingInstalls -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
                -UseArpEntries -ArpEntries $arp -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @())
        $arpLeft.Count | Should -BeGreaterThan 0

        $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $script:SampleList)
        $wgLeft = @(Get-WauConfigDeployerRemainingInstalls -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $rows)
        $wgLeft.Count | Should -BeGreaterThan 0
    }

    It 'detects RARLab.WinRAR by winget id when the display name is missing' {
        $rows = @([pscustomobject]@{ Name = ''; Id = 'RARLab.WinRAR'; Version = '7.01'; Source = 'winget'; Line = 'RARLab.WinRAR' })
        $left = @(Get-WauConfigDeployerRemainingInstalls -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $rows)
        ($left -join ' ') | Should -Match 'RARLab\.WinRAR'

        $lower = @([pscustomobject]@{ Name = 'rarlab.winrar'; Id = 'rarlab.winrar'; Version = '7.01'; Source = 'winget'; Line = 'rarlab.winrar' })
        $leftLower = @(Get-WauConfigDeployerRemainingInstalls -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $lower)
        ($leftLower -join ' ') | Should -Match 'rarlab\.winrar'
    }

    It 'detects licensed Acrobat Pro from winget id or ARP name' {
        Test-WauConfigDeployerLicensedAcrobatPresent -UseWingetPackages -WingetPackages @(
            [pscustomobject]@{ Name = 'Adobe Acrobat'; Id = 'Adobe.Acrobat.Pro'; Version = '1'; Source = 'winget'; Line = 'Adobe Acrobat Adobe.Acrobat.Pro' }
        ) -UseArpEntries -ArpEntries @() | Should -BeTrue
        Test-WauConfigDeployerLicensedAcrobatPresent -UseWingetPackages -WingetPackages @(
            [pscustomobject]@{ Name = 'Adobe Acrobat Reader'; Id = 'Adobe.Acrobat.Reader.64-bit'; Version = '1'; Source = 'winget'; Line = 'Adobe Acrobat Reader' }
        ) -UseArpEntries -ArpEntries @(
            [pscustomobject]@{ DisplayName = 'Adobe Acrobat (64-bit)' }
        ) | Should -BeFalse
        Test-WauConfigDeployerLicensedAcrobatPresent -UseWingetPackages -WingetPackages @() -UseArpEntries -ArpEntries @(
            [pscustomobject]@{ DisplayName = 'Adobe Acrobat Pro' }
        ) | Should -BeTrue
    }

    It 'maps WinRAR and classic / Store / MSIX Acrobat Reader product keys' {
        Get-WauConfigDeployerRemovalProductKey -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' | Should -Be 'RARLab.WinRAR'
        Get-WauConfigDeployerRemovalProductKey -Id 'Adobe.Acrobat.Reader.64-bit' | Should -Be 'Adobe.Acrobat.Reader.64-bit'
        Get-WauConfigDeployerRemovalProductKey -Id 'XPDP273C0XHQH2' -AppxName 'AdobeAcrobatReaderCoreApp' | Should -Be 'Adobe.Acrobat.Reader.64-bit'
        Get-WauConfigDeployerRemovalProductKey -Id 'MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw' | Should -Be 'Adobe.Acrobat.Reader.64-bit'
        Get-WauConfigDeployerRemovalProductKey -Id 'Adobe.ExpressPhotos' | Should -Be 'Adobe.ExpressPhotos'
    }

    It 'detects Store Acrobat Reader from truncated MSIX id and Appx' {
        $truncated = @(ConvertFrom-WauConfigDeployerWingetListText -Text @'
Name                           Id                                                                 Version      Source
------------------------------------------------------------------------------------------------------------------------
Adobe Acrobat                  MSIX\AdobeAcrobatReaderCoreAp...                                    24.005.20320
'@)
        $left = @(Get-WauConfigDeployerRemainingInstalls -Id 'XPDP273C0XHQH2' -DisplayNameMatch 'AdobeAcrobatReaderCoreApp' `
                -AppxName 'AdobeAcrobatReaderCoreApp' -PackageFamilyName 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw' `
                -NameQuery 'AdobeAcrobatReaderCoreAp' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $truncated)
        ($left -join ' ') | Should -Match 'AdobeAcrobatReaderCoreAp'

        $appx = @([pscustomobject]@{
                Name              = 'AdobeAcrobatReaderCoreApp'
                PackageFamilyName = 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw'
                PackageFullName   = 'AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw'
            })
        $appxLeft = @(Get-WauConfigDeployerRemainingInstalls -Id 'XPDP273C0XHQH2' -DisplayNameMatch 'AdobeAcrobatReaderCoreApp' `
                -AppxName 'AdobeAcrobatReaderCoreApp' -PackageFamilyName 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw' `
                -NameQuery 'AdobeAcrobatReaderCoreAp' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages $appx -UseWingetPackages -WingetPackages @())
        $appxLeft.Count | Should -BeGreaterThan 0
    }
}

Describe 'Removal entry behaviour' {
    BeforeEach {
        $script:RemainingCalls = 0
        $script:ToastCount = 0
        Mock Get-WauConfigDeployerArpEntries { @() }
        Mock Send-WauConfigDeployerRemovalNotify {
            $script:ToastCount++
            [pscustomobject]@{ Method = 'mock'; Ok = $true }
        }
    }

    It 'skips an absent app and does not toast' {
        Mock Get-WauConfigDeployerRemainingInstalls { @() }
        Mock Uninstall-WauConfigDeployerGenericSilent { throw 'uninstall should not run' }
        $result = Invoke-WauConfigDeployerRemovalEntry -Entry @{
            id = 'RARLab.WinRAR'; displayNameMatch = 'WinRAR'; notify = $true
            uninstallExe = 'WinRAR\uninstall.exe'; silentArgs = @('/S')
        } -Config @{ removalNotify = @{ enabled = $true } }
        $result.Status | Should -Be 'skipped'
        $result.Notified | Should -BeFalse
        $script:ToastCount | Should -Be 0
        ($result.Logs.Message -join "`n") | Should -Match 'not installed \(ARP/winget/Appx\); skip'
    }

    It 'marks a failed uninstall and counts it as failed' {
        Mock Get-WauConfigDeployerRemainingInstalls { @('ARP:WinRAR') }
        Mock Uninstall-WauConfigDeployerGenericSilent {
            [pscustomobject]@{ Ok = $false; Actions = @('winget failed'); UiSeen = @(); FailReason = 'ARP/Appx/winget leftovers' }
        }
        $result = Invoke-WauConfigDeployerRemovalEntry -Entry @{
            id = 'RARLab.WinRAR'; displayNameMatch = 'WinRAR'; notify = $true
            uninstallExe = 'WinRAR\uninstall.exe'; silentArgs = @('/S'); killProcesses = @('WinRAR')
        } -Config @{ removalNotify = @{ enabled = $true } }
        $result.Status | Should -Be 'failed'
        ($result.Logs.Message -join "`n") | Should -Match 'removal incomplete'
    }

    It 'passes JSON uninstallExe and silentArgs into the generic uninstall' {
        Mock Get-WauConfigDeployerRemainingInstalls {
            $script:RemainingCalls++
            if ($script:RemainingCalls -eq 1) { return @('ARP:Notepad++') }
            return @()
        }
        Mock Uninstall-WauConfigDeployerGenericSilent {
            $script:SeenRel = @($SilentUninstallRelPaths)
            $script:SeenArgs = @($SilentArgs)
            [pscustomobject]@{ Ok = $true; Actions = @('ran uninstall'); UiSeen = @(); FailReason = $null }
        }
        $result = Invoke-WauConfigDeployerRemovalEntry -Entry @{
            id = 'Notepad++.Notepad++'; displayNameMatch = 'Notepad\+\+'; notify = $false
            uninstallExe = 'Notepad++\uninstall.exe'; silentArgs = @('/S'); killProcesses = @('notepad++')
        } -Config @{ removalNotify = @{ enabled = $false } }
        $result.Status | Should -Be 'removed'
        $script:SeenRel | Should -Contain 'Notepad++\uninstall.exe'
        $script:SeenArgs | Should -Contain '/S'
    }

    It 'sends one success toast when the same product is removed twice' {
        Mock Get-WauConfigDeployerRemainingInstalls {
            $script:RemainingCalls++
            if ($script:RemainingCalls % 2 -eq 1) { return @('winget:Adobe Acrobat') }
            return @()
        }
        Mock Test-WauConfigDeployerLicensedAcrobatPresent { $false }
        Mock Uninstall-WauConfigDeployerAdobeReaderSilent {
            [pscustomobject]@{ Ok = $true; Actions = @('removed reader'); UiSeen = @(); FailReason = $null }
        }
        $notified = @{}
        $cfg = @{ removalNotify = @{ enabled = $true } }
        $first = Invoke-WauConfigDeployerRemovalEntry -Entry @{
            id = 'Adobe.Acrobat.Reader.64-bit'; displayNameMatch = 'Adobe Acrobat'; notify = $true
        } -Config $cfg -NotifiedProducts $notified
        $second = Invoke-WauConfigDeployerRemovalEntry -Entry @{
            id = 'XPDP273C0XHQH2'; displayNameMatch = 'AdobeAcrobatReaderCoreApp'; notify = $true
            appxName = 'AdobeAcrobatReaderCoreApp'
        } -Config $cfg -NotifiedProducts $notified
        $first.Status | Should -Be 'removed'
        $second.Status | Should -Be 'removed'
        $first.Notified | Should -BeTrue
        $second.Notified | Should -BeFalse
        $script:ToastCount | Should -Be 1
        ($second.Logs.Message -join "`n") | Should -Match 'already notified'
    }
}

Describe 'Remove-UnwantedApps skip and toast policy' {
    It 'keeps Adobe Reader guards and does not hardcode desktop uninstall dispatch' {
        $scriptPath = Join-Path $script:Root 'scripts/Remove-UnwantedApps.ps1'
        $text = Get-Content -LiteralPath $scriptPath -Raw
        $text | Should -Match 'Invoke-WauConfigDeployerRemovalEntry'
        $text | Should -Not -Match 'Notepad\\\+\\\+\\.Notepad'
        $text | Should -Not -Match '7zip\\.7zip'
        $text | Should -Not -Match 'RARLab\\.WinRAR'
        $text | Should -Not -Match 'Uninstall-WauConfigDeployerFirefoxSilent'
        $text | Should -Not -Match 'Mozilla\.Firefox'
        $silent = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.SilentUninstall.ps1') -Raw
        $silent | Should -Match 'winget uninstall --id \$Id --exact --silent'
        $silent | Should -Not -Match 'helper\.exe /S'
        $silent | Should -Not -Match 'AdobeDesktopService'
        $silent | Should -Match '\^Adobe Acrobat Update Task\$'
        $silent | Should -Not -Match '\(\?i\)Adobe\|Acrobat\|ARM'
        $silent | Should -Match 'licensed Acrobat present; skipped Reader removal'
        $silent | Should -Match 'skipped licensed package'
        $silent | Should -Not -Match "list', '--output', 'json'"
        $silent | Should -Not -Match 'DesktopAppInstaller_\*_x64__'
        $silent | Should -Match 'no folder wipe'
        $fnStart = $silent.IndexOf('function Get-WauConfigDeployerWingetInstalledPackages')
        $fnEnd = $silent.IndexOf('function Find-WauConfigDeployerWingetListMatches')
        $fnBody = $silent.Substring($fnStart, $fnEnd - $fnStart)
        $fnBody | Should -Not -Match 'ConvertFrom-WauConfigDeployerWingetListJson'
        $fnBody | Should -Match 'ConvertFrom-WauConfigDeployerWingetListText'
    }

    It 'does not kill helper or another app from the stray UI killer' {
        $silent = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.SilentUninstall.ps1') -Raw
        $silent | Should -Not -Match "Stop-WauConfigDeployerNamedProcesses -Names @\(\s*'helper'"
        $start = $silent.IndexOf('function Stop-WauConfigDeployerStrayInstallerUi')
        $end = $silent.IndexOf('function Invoke-WauConfigDeployerHiddenProcess')
        $body = $silent.Substring($start, $end - $start)
        $body | Should -Match 'msiexec'
        $body | Should -Not -Match "'helper'"
        $body | Should -Not -Match "'notepad\+\+'"
    }

    It 'suppresses Microsoft and Windows package ids and keeps other removal-list notify enabled' {
        Test-WauConfigDeployerNotifySuppressedId -Id 'Microsoft.Edge' | Should -BeTrue
        Test-WauConfigDeployerNotifySuppressedId -Id 'microsoft.windowsapp' | Should -BeTrue
        Test-WauConfigDeployerNotifySuppressedId -Id 'Microsoft.WindowsAppRuntime.1.4' | Should -BeTrue
        Test-WauConfigDeployerNotifySuppressedId -Id 'Microsoft.VCRedist.2015+.x64' | Should -BeTrue
        Test-WauConfigDeployerNotifySuppressedId -Id 'Windows.Something' | Should -BeTrue
        Test-WauConfigDeployerNotifySuppressedId -Id 'MSIX\Microsoft.WindowsTerminal_1.0.0.0_x64__8wekyb3d8bbwe' | Should -BeTrue
        Test-WauConfigDeployerNotifySuppressedId -Id 'RARLab.WinRAR' | Should -BeFalse

        $rar = Get-WauConfigDeployerRemovalNotifySettings -Config @{ removalNotify = @{ enabled = $true } } -AppEntry @{ notify = $true } -AppDisplayName 'WinRAR' -AppId 'RARLab.WinRAR'
        $rar.Enabled | Should -BeTrue
        $rar.MessageAfter | Should -Be 'Removed from your computer'
        $rar.MessageFail | Should -Be 'Could not be removed from your computer'

        $ms = Get-WauConfigDeployerRemovalNotifySettings -Config @{ removalNotify = @{ enabled = $true } } -AppEntry @{ notify = $true } -AppDisplayName 'Microsoft Edge' -AppId 'Microsoft.Edge'
        $ms.Enabled | Should -BeFalse
        $ms.Suppressed | Should -BeTrue
    }

    It 'XML-escapes user-task toast text and keeps apostrophes' {
        $script = New-WauConfigDeployerUserTaskToastScript -Title "A&B's App" -Message 'Removed from your computer'
        $script | Should -Match ([regex]::Escape("<text>A&amp;B's App</text>"))
        $script | Should -Not -Match "A&B''s App"
        $script | Should -Not -Match ([regex]::Escape("<text>A&B's App</text>"))
    }

    It 'uses Simplistic NoIcon progress toast when simplistic layer is stamped' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ('wau-rem-simp-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $dir 'WauConfigDeployer') -Force | Out-Null
        $prevProgramData = $env:ProgramData
        $script:LastRemovalArgs = $null
        try {
            $env:ProgramData = $dir
            Write-WauConfigDeployerLayerStamp -Layer simplistic -PackageVersion '0.1.36' -Path (Join-Path $dir 'WauConfigDeployer\layers.json')
            Mock Send-WauConfigDeployerRemovalNotify {
                $script:LastRemovalArgs = @{
                    Title       = $Title
                    Message     = $Message
                    MessageType = $MessageType
                    NoIcon      = [bool]$NoIcon
                    Progress    = $Progress
                }
                [pscustomobject]@{ Method = 'mock'; Ok = $true }
            }
            $settings = Get-WauConfigDeployerRemovalNotifySettings -Config @{ removalNotify = @{ enabled = $true } } `
                -AppEntry @{ notify = $true } -AppDisplayName '7-Zip' -AppId '7zip.7zip'
            $null = Send-WauConfigDeployerRemovalOutcomeNotify -NotifySettings $settings -Removed:$true -TimeoutSeconds 1
            $script:LastRemovalArgs.Title | Should -Be 'Software update'
            $script:LastRemovalArgs.NoIcon | Should -BeTrue
            $script:LastRemovalArgs.Progress.Status | Should -Be 'Removed'
            $script:LastRemovalArgs.Progress.Title | Should -Be '7-Zip'
            $script:LastRemovalArgs.Progress.ValueStringOverride | Should -Be 'Removed from your computer'
            $script:LastRemovalArgs.MessageType | Should -Be 'info'
        }
        finally {
            if ($null -eq $prevProgramData) { Remove-Item Env:\ProgramData -ErrorAction SilentlyContinue }
            else { $env:ProgramData = $prevProgramData }
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'keeps classic removal copy when simplistic layer is absent but still NoIcon' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ('wau-rem-classic-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $dir 'WauConfigDeployer') -Force | Out-Null
        $prevProgramData = $env:ProgramData
        $script:LastRemovalArgs = $null
        try {
            $env:ProgramData = $dir
            Write-WauConfigDeployerLayerStamp -Layer core -PackageVersion '0.1.36' -Path (Join-Path $dir 'WauConfigDeployer\layers.json')
            Mock Send-WauConfigDeployerRemovalNotify {
                $script:LastRemovalArgs = @{
                    Title       = $Title
                    Message     = $Message
                    MessageType = $MessageType
                    NoIcon      = [bool]$NoIcon
                    Progress    = $Progress
                }
                [pscustomobject]@{ Method = 'mock'; Ok = $true }
            }
            $settings = Get-WauConfigDeployerRemovalNotifySettings -Config @{ removalNotify = @{ enabled = $true } } `
                -AppEntry @{ notify = $true } -AppDisplayName '7-Zip' -AppId '7zip.7zip'
            $null = Send-WauConfigDeployerRemovalOutcomeNotify -NotifySettings $settings -Removed:$true -TimeoutSeconds 1
            $script:LastRemovalArgs.Title | Should -Be '7-Zip'
            $script:LastRemovalArgs.Message | Should -Be 'Removed from your computer'
            $script:LastRemovalArgs.MessageType | Should -Be 'success'
            $script:LastRemovalArgs.NoIcon | Should -BeTrue
            $script:LastRemovalArgs.Progress | Should -BeNullOrEmpty
        }
        finally {
            if ($null -eq $prevProgramData) { Remove-Item Env:\ProgramData -ErrorAction SilentlyContinue }
            else { $env:ProgramData = $prevProgramData }
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
