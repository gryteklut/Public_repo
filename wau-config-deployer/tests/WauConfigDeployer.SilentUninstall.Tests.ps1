#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WauConfigDeployer.SilentUninstall.ps1')
    . (Join-Path $root 'Shared/WauConfigDeployer.Notify.ps1')
    $script:Root = $root
    $script:SampleList = @'
Name                           Id                                                                 Version      Source
------------------------------------------------------------------------------------------------------------------------
Mozilla Firefox                MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2                   162.0.1
Mozilla Firefox (x64 en-US)    Mozilla.Firefox                                                    135.0.1       winget
Mozilla Firefox ESR (x64 en-US) Mozilla.Firefox.ESR                                               128.7.0       winget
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

    It 'detects Firefox refresh / helper uninstall UI' {
        Test-WauConfigDeployerUninstallerWindow -ProcessName 'helper' -MainWindowTitle 'Firefox' | Should -BeTrue
        Test-WauConfigDeployerUninstallerWindow -ProcessName 'firefox' -MainWindowTitle 'Refresh Firefox Instead?' | Should -BeTrue
    }

    It 'does not treat a running Firefox browser window as uninstall UI' {
        Test-WauConfigDeployerUninstallerWindow -ProcessName 'firefox' -MainWindowTitle 'Mozilla Firefox' | Should -BeFalse
    }
}

Describe 'MSIX / Store identity' {
    It 'parses Kim screenshot MSIX winget id' {
        $p = ConvertFrom-WauConfigDeployerMsixPackageId -Id 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
        $p.Name | Should -Be 'Mozilla.Firefox'
        $p.PackageFamilyName | Should -Be 'Mozilla.Firefox_n80bbvh6b1yt2'
        $p.Version | Should -Be '162.0.1.0'
        Test-WauConfigDeployerMsixWingetId -Id 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2' | Should -BeTrue
        Test-WauConfigDeployerStoreProductId -Id '9NZVDKPMR9RD' | Should -BeTrue
        Get-WauConfigDeployerKnownStoreAppxName -Id '9NZVDKPMR9RD' | Should -Be 'Mozilla.Firefox'
        Test-WauConfigDeployerStoreProductId -Id 'XPDP273C0XHQH2' | Should -BeTrue
        Get-WauConfigDeployerKnownStoreAppxName -Id 'XPDP273C0XHQH2' | Should -Be 'AdobeAcrobatReaderCoreApp'
        Get-WauConfigDeployerKnownStoreAppxName -Id 'Adobe.ExpressPhotos' | Should -Be 'AdobeSystemsIncorporated.AdobePhotoshopExpress'
    }

    It 'parses truncated and full Adobe Reader MSIX winget ids' {
        $full = ConvertFrom-WauConfigDeployerMsixPackageId -Id 'MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw'
        $full.Name | Should -Be 'AdobeAcrobatReaderCoreApp'
        $full.PackageFamilyName | Should -Be 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw'
        Test-WauConfigDeployerMsixWingetId -Id 'MSIX\AdobeAcrobatReaderCoreAp...' | Should -BeTrue
    }
}

Describe 'winget list name search' {
    It 'returns every Mozilla Firefox match including MSIX, not only the first hit' {
        $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $script:SampleList)
        $rows.Count | Should -BeGreaterThan 3
        $hits = @(Find-WauConfigDeployerWingetListMatches -Query 'Mozilla Firefox' -Packages $rows)
        $ids = @($hits | ForEach-Object { $_.Id })
        $ids | Should -Contain 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
        $ids | Should -Contain 'Mozilla.Firefox'
        $ids | Should -Not -Contain 'Mozilla.Firefox.ESR'
        $hits.Count | Should -Be 2
    }

    It 'matches mozilla.firefox id case-insensitively when the list shows the winget id' {
        $rows = @(
            [pscustomobject]@{ Name = 'mozilla.firefox'; Id = 'mozilla.firefox'; Version = '162.0'; Source = 'winget'; Line = 'mozilla.firefox mozilla.firefox' },
            [pscustomobject]@{ Name = 'Mozilla Firefox'; Id = 'Mozilla.Firefox'; Version = '162.0'; Source = 'winget'; Line = 'Mozilla Firefox Mozilla.Firefox' }
        )
        $hits = @(Find-WauConfigDeployerWingetListMatches -Query 'Mozilla Firefox' -Packages $rows)
        @($hits | ForEach-Object { $_.Id }) | Should -Contain 'mozilla.firefox'
        @($hits | ForEach-Object { $_.Id }) | Should -Contain 'Mozilla.Firefox'
        $idHits = @(Find-WauConfigDeployerWingetListMatches -Query 'Mozilla.Firefox' -Packages $rows)
        @($idHits | ForEach-Object { $_.Id }) | Should -Contain 'mozilla.firefox'
        Test-WauConfigDeployerClassicFirefoxWingetId -Id 'mozilla.firefox' | Should -BeTrue
        Test-WauConfigDeployerPackageIdEquals -Left 'Mozilla.Firefox' -Right 'mozilla.firefox' | Should -BeTrue
    }

    It 'matches firefox substring across Store and classic rows' {
        $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $script:SampleList)
        $hits = @(Find-WauConfigDeployerWingetListMatches -Query 'firefox' -Packages $rows)
        @($hits | ForEach-Object { $_.Id }) | Should -Contain 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
        @($hits | ForEach-Object { $_.Id }) | Should -Contain 'Mozilla.Firefox'
        $hits.Count | Should -BeGreaterThan 1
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
        $c = @(Get-WauConfigDeployerWingetCandidatePaths)
        ($c -join "`n") | Should -Match 'DesktopAppInstaller|WindowsApps\\winget\.exe|WindowsApps/winget\.exe'
    }
}

Describe 'Removal presence and product keys' {
    It 'treats empty ARP, Appx, and winget fixtures as not installed' {
        Test-WauConfigDeployerRemovalAppPresent -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() |
            Should -BeFalse
        Test-WauConfigDeployerRemovalAppPresent -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' -NameQuery 'Mozilla Firefox' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() `
            -UseFirefoxInstallDirs -FirefoxInstallDirs @() |
            Should -BeFalse
    }

    It 'detects WinRAR from ARP or winget list' {
        $arp = @([pscustomobject]@{ DisplayName = 'WinRAR 7.01 (64-bit)' })
        Test-WauConfigDeployerRemovalAppPresent -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
            -UseArpEntries -ArpEntries $arp -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() |
            Should -BeTrue

        $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $script:SampleList)
        Test-WauConfigDeployerRemovalAppPresent -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $rows |
            Should -BeTrue
    }

    It 'detects Store Firefox from MSIX winget id and Appx' {
        $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $script:SampleList)
        $left = @(Get-WauConfigDeployerRemainingInstalls -Id '9NZVDKPMR9RD' -DisplayNameMatch 'Mozilla Firefox' `
                -AppxName 'Mozilla.Firefox' -PackageFamilyName 'Mozilla.Firefox_n80bbvh6b1yt2' -NameQuery 'Mozilla Firefox' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $rows `
                -UseFirefoxInstallDirs -FirefoxInstallDirs @())
        ($left -join ' ') | Should -Match 'MSIX\\Mozilla\.Firefox_'

        $appx = @([pscustomobject]@{
                Name              = 'Mozilla.Firefox'
                PackageFamilyName = 'Mozilla.Firefox_n80bbvh6b1yt2'
                PackageFullName   = 'Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
            })
        Test-WauConfigDeployerRemovalAppPresent -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' -NameQuery 'Mozilla Firefox' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages $appx -UseWingetPackages -WingetPackages @() `
            -UseFirefoxInstallDirs -FirefoxInstallDirs @() |
            Should -BeTrue
    }

    It 'detects Mozilla.Firefox by winget id when the display name is missing' {
        $rows = @([pscustomobject]@{ Name = ''; Id = 'Mozilla.Firefox'; Version = '162.0'; Source = 'winget'; Line = 'Mozilla.Firefox' })
        $left = @(Get-WauConfigDeployerRemainingInstalls -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' -NameQuery 'Mozilla Firefox' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $rows `
                -UseFirefoxInstallDirs -FirefoxInstallDirs @())
        ($left -join ' ') | Should -Match 'Mozilla\.Firefox'
        Test-WauConfigDeployerClassicFirefoxWingetId -Id 'Mozilla.Firefox' | Should -BeTrue
        Test-WauConfigDeployerClassicFirefoxWingetId -Id 'mozilla.firefox' | Should -BeTrue
        Test-WauConfigDeployerClassicFirefoxWingetId -Id 'Mozilla.Firefox.ESR' | Should -BeFalse
        Test-WauConfigDeployerClassicFirefoxWingetId -Id 'Mozilla.Firefox.de' | Should -BeTrue

        $lower = @([pscustomobject]@{ Name = 'mozilla.firefox'; Id = 'mozilla.firefox'; Version = '162.0'; Source = 'winget'; Line = 'mozilla.firefox' })
        $leftLower = @(Get-WauConfigDeployerRemainingInstalls -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' -NameQuery 'Mozilla Firefox' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $lower `
                -UseFirefoxInstallDirs -FirefoxInstallDirs @())
        ($leftLower -join ' ') | Should -Match 'mozilla\.firefox'
        Test-WauConfigDeployerRemovalAppPresent -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' -NameQuery 'Mozilla Firefox' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $lower `
            -UseFirefoxInstallDirs -FirefoxInstallDirs @() |
            Should -BeTrue
    }

    It 'treats leftover firefox.exe as still installed' {
        $dir = Join-Path $TestDrive 'Mozilla Firefox'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'firefox.exe') -Value 'stub'
        Test-WauConfigDeployerRemovalAppPresent -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' -NameQuery 'Mozilla Firefox' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() `
            -UseFirefoxInstallDirs -FirefoxInstallDirs @($dir) |
            Should -BeTrue
    }

    It 'finds per-user Firefox helper paths under each profile LocalAppData' {
        $dirs = @(Get-WauConfigDeployerFirefoxInstallDirs -UserProfileRoots @('C:\Users\Kim') -ProgramRoots @('C:\Program Files'))
        $dirs | Should -Contain 'C:\Program Files\Mozilla Firefox'
        $dirs | Should -Contain 'C:\Users\Kim\AppData\Local\Mozilla Firefox'
        $helpers = @(Get-WauConfigDeployerFirefoxHelperPaths -UserProfileRoots @('C:\Users\Kim') -ProgramRoots @('C:\Program Files'))
        $helpers | Should -Contain 'C:\Users\Kim\AppData\Local\Mozilla Firefox\uninstall\helper.exe'
        $helpers | Should -Contain 'C:\Program Files\Mozilla Firefox\uninstall\helper.exe'
    }

    It 'does not treat Firefox ESR ARP as classic Mozilla Firefox' {
        $arp = @([pscustomobject]@{ DisplayName = 'Mozilla Firefox ESR 128.7.0 (x64 en-US)' })
        Test-WauConfigDeployerRemovalAppPresent -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' -NameQuery 'Mozilla Firefox' `
            -UseArpEntries -ArpEntries $arp -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() `
            -UseFirefoxInstallDirs -FirefoxInstallDirs @() |
            Should -BeFalse
        Test-WauConfigDeployerRemovalAppPresent -Id 'Mozilla.Firefox.ESR' -DisplayNameMatch 'Firefox ESR' -NameQuery 'Firefox ESR' `
            -UseArpEntries -ArpEntries $arp -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() `
            -UseFirefoxInstallDirs -FirefoxInstallDirs @() |
            Should -BeTrue
    }

    It 'maps classic, Store, and MSIX Firefox to one product and keeps ESR separate' {
        Get-WauConfigDeployerRemovalProductKey -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' | Should -Be 'Mozilla.Firefox'
        Get-WauConfigDeployerRemovalProductKey -Id '9NZVDKPMR9RD' -AppxName 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' | Should -Be 'Mozilla.Firefox'
        Get-WauConfigDeployerRemovalProductKey -Id 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2' | Should -Be 'Mozilla.Firefox'
        Get-WauConfigDeployerRemovalProductKey -Id 'Mozilla.Firefox.ESR' -DisplayNameMatch 'Firefox ESR' | Should -Be 'Mozilla.Firefox.ESR'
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
        Test-WauConfigDeployerRemovalAppPresent -Id 'XPDP273C0XHQH2' -DisplayNameMatch 'AdobeAcrobatReaderCoreApp' `
            -AppxName 'AdobeAcrobatReaderCoreApp' -PackageFamilyName 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw' `
            -NameQuery 'AdobeAcrobatReaderCoreAp' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages $appx -UseWingetPackages -WingetPackages @() |
            Should -BeTrue
    }
}

Describe 'Remove-UnwantedApps skip and toast policy' {
    It 'skips absent apps before uninstall and toasts success or failure after the attempt' {
        $scriptPath = Join-Path $script:Root 'scripts/Remove-UnwantedApps.ps1'
        $text = Get-Content -LiteralPath $scriptPath -Raw
        $text | Should -Match 'not installed \(ARP/winget/Appx\); skip'
        $text | Should -Match 'Get-WauConfigDeployerRemainingInstalls'
        $text | Should -Match 'MessageAfter'
        $text | Should -Match 'MessageFail'
        $text | Should -Match 'already notified'
        $text | Should -Match 'Microsoft/Windows'
        $text | Should -Not -Match 'notify-before'
        $text | Should -Not -Match 'MessageBefore'
        $skipIdx = $text.IndexOf('not installed (ARP/winget/Appx); skip')
        $processIdx = $text.IndexOf('Processing $id (silent)')
        $uninstallIdx = $text.IndexOf('Uninstall-WauConfigDeployerFirefoxSilent')
        $afterIdx = $text.IndexOf('MessageAfter')
        $failIdx = $text.IndexOf('MessageFail')
        $skipIdx | Should -BeGreaterThan 0
        $processIdx | Should -BeGreaterThan $skipIdx
        $uninstallIdx | Should -BeGreaterThan $processIdx
        $afterIdx | Should -BeGreaterThan $uninstallIdx
        $failIdx | Should -BeGreaterThan $uninstallIdx
    }

    It 'suppresses Microsoft and Windows package ids and keeps Firefox notify enabled' {
        Test-WauConfigDeployerNotifySuppressedId -Id 'Microsoft.Edge' | Should -BeTrue
        Test-WauConfigDeployerNotifySuppressedId -Id 'microsoft.windowsapp' | Should -BeTrue
        Test-WauConfigDeployerNotifySuppressedId -Id 'Windows.Something' | Should -BeTrue
        Test-WauConfigDeployerNotifySuppressedId -Id 'MSIX\Microsoft.WindowsTerminal_1.0.0.0_x64__8wekyb3d8bbwe' | Should -BeTrue
        Test-WauConfigDeployerNotifySuppressedId -Id 'Mozilla.Firefox' | Should -BeFalse
        Test-WauConfigDeployerNotifySuppressedId -Id 'RARLab.WinRAR' | Should -BeFalse

        $ff = Get-WauConfigDeployerRemovalNotifySettings -Config @{ removalNotify = @{ enabled = $true } } -AppEntry @{ notify = $true } -AppDisplayName 'Mozilla Firefox' -AppId 'Mozilla.Firefox'
        $ff.Enabled | Should -BeTrue
        $ff.MessageAfter | Should -Be 'Removed from your computer'
        $ff.MessageFail | Should -Be 'Could not be removed from your computer'

        $ms = Get-WauConfigDeployerRemovalNotifySettings -Config @{ removalNotify = @{ enabled = $true } } -AppEntry @{ notify = $true } -AppDisplayName 'Microsoft Edge' -AppId 'Microsoft.Edge'
        $ms.Enabled | Should -BeFalse
        $ms.Suppressed | Should -BeTrue
    }
}
