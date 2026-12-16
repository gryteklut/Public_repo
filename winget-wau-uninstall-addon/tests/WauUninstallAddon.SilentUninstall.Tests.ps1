#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WauUninstallAddon.SilentUninstall.ps1')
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
        Test-WauUninstallAddonUninstallerWindow -ProcessName 'notepad' -MainWindowTitle 'removal_list.json - Notepad' | Should -BeFalse
        Test-WauUninstallAddonUninstallerWindow -ProcessName 'Notepad' -MainWindowTitle 'removal_list.json' | Should -BeFalse
    }

    It 'detects Firefox refresh / helper uninstall UI' {
        Test-WauUninstallAddonUninstallerWindow -ProcessName 'helper' -MainWindowTitle 'Firefox' | Should -BeTrue
        Test-WauUninstallAddonUninstallerWindow -ProcessName 'firefox' -MainWindowTitle 'Refresh Firefox Instead?' | Should -BeTrue
    }

    It 'does not treat a running Firefox browser window as uninstall UI' {
        Test-WauUninstallAddonUninstallerWindow -ProcessName 'firefox' -MainWindowTitle 'Mozilla Firefox' | Should -BeFalse
    }
}

Describe 'MSIX / Store identity' {
    It 'parses Kim screenshot MSIX winget id' {
        $p = ConvertFrom-WauUninstallAddonMsixPackageId -Id 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
        $p.Name | Should -Be 'Mozilla.Firefox'
        $p.PackageFamilyName | Should -Be 'Mozilla.Firefox_n80bbvh6b1yt2'
        $p.Version | Should -Be '162.0.1.0'
        Test-WauUninstallAddonMsixWingetId -Id 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2' | Should -BeTrue
        Test-WauUninstallAddonStoreProductId -Id '9NZVDKPMR9RD' | Should -BeTrue
        Get-WauUninstallAddonKnownStoreAppxName -Id '9NZVDKPMR9RD' | Should -Be 'Mozilla.Firefox'
        Test-WauUninstallAddonStoreProductId -Id 'XPDP273C0XHQH2' | Should -BeTrue
        Get-WauUninstallAddonKnownStoreAppxName -Id 'XPDP273C0XHQH2' | Should -Be 'AdobeAcrobatReaderCoreApp'
        Get-WauUninstallAddonKnownStoreAppxName -Id 'Adobe.ExpressPhotos' | Should -Be 'AdobeSystemsIncorporated.AdobePhotoshopExpress'
    }

    It 'parses truncated and full Adobe Reader MSIX winget ids' {
        $full = ConvertFrom-WauUninstallAddonMsixPackageId -Id 'MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw'
        $full.Name | Should -Be 'AdobeAcrobatReaderCoreApp'
        $full.PackageFamilyName | Should -Be 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw'
        Test-WauUninstallAddonMsixWingetId -Id 'MSIX\AdobeAcrobatReaderCoreAp...' | Should -BeTrue
    }
}

Describe 'winget list name search' {
    It 'returns every Mozilla Firefox match including MSIX, not only the first hit' {
        $rows = @(ConvertFrom-WauUninstallAddonWingetListText -Text $script:SampleList)
        $rows.Count | Should -BeGreaterThan 3
        $hits = @(Find-WauUninstallAddonWingetListMatches -Query 'Mozilla Firefox' -Packages $rows)
        $ids = @($hits | ForEach-Object { $_.Id })
        $ids | Should -Contain 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
        $ids | Should -Contain 'Mozilla.Firefox'
        $ids | Should -Not -Contain 'Mozilla.Firefox.ESR'
        $hits.Count | Should -Be 2
    }

    It 'matches firefox substring across Store and classic rows' {
        $rows = @(ConvertFrom-WauUninstallAddonWingetListText -Text $script:SampleList)
        $hits = @(Find-WauUninstallAddonWingetListMatches -Query 'firefox' -Packages $rows)
        @($hits | ForEach-Object { $_.Id }) | Should -Contain 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
        @($hits | ForEach-Object { $_.Id }) | Should -Contain 'Mozilla.Firefox'
        $hits.Count | Should -BeGreaterThan 1
    }

    It 'matches Store/MSIX Acrobat Reader by AdobeAcrobatReaderCoreAp substring' {
        $rows = @(ConvertFrom-WauUninstallAddonWingetListText -Text $script:SampleList)
        $hits = @(Find-WauUninstallAddonWingetListMatches -Query 'AdobeAcrobatReaderCoreAp' -Packages $rows)
        @($hits | ForEach-Object { $_.Id }) | Should -Contain 'MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw'
        $truncated = @(ConvertFrom-WauUninstallAddonWingetListText -Text @'
Name                           Id                                                                 Version      Source
------------------------------------------------------------------------------------------------------------------------
Adobe Acrobat                  MSIX\AdobeAcrobatReaderCoreAp...                                    24.005.20320
'@)
        $truncHits = @(Find-WauUninstallAddonWingetListMatches -Query 'AdobeAcrobatReaderCoreAp' -Packages $truncated)
        $truncHits.Count | Should -Be 1
        $truncHits[0].Id | Should -Match 'AdobeAcrobatReaderCoreAp'
    }

    It 'finds Adobe Express Photos by display name and keeps App Installer unmatched' {
        $rows = @(ConvertFrom-WauUninstallAddonWingetListText -Text $script:SampleList)
        $hits = @(Find-WauUninstallAddonWingetListMatches -Query 'Express Photos' -Packages $rows)
        $hits.Count | Should -Be 1
        $hits[0].Id | Should -Be 'Adobe.ExpressPhotos'
        $appInstaller = @(Find-WauUninstallAddonWingetListMatches -Query 'Express Photos' -Packages @(
                [pscustomobject]@{ Name = 'App Installer'; Id = 'Microsoft.AppInstaller'; Version = '1.0'; Source = 'winget'; Line = 'App Installer Microsoft.AppInstaller' }
            ))
        $appInstaller.Count | Should -Be 0
    }

    It 'finds WinRAR by display name' {
        $rows = @(ConvertFrom-WauUninstallAddonWingetListText -Text $script:SampleList)
        $hits = @(Find-WauUninstallAddonWingetListMatches -Query 'WinRAR' -Packages $rows)
        $hits.Count | Should -Be 1
        $hits[0].Id | Should -Be 'RARLab.WinRAR'
    }

    It 'unescapes Notepad++ displayNameMatch for list search' {
        ConvertFrom-WauUninstallAddonDisplayNameQuery -DisplayNameMatch 'Notepad\+\+' | Should -Be 'Notepad++'
    }
}

Describe 'SYSTEM winget path candidates' {
    It 'includes the machine App Installer WindowsApps location' {
        $c = @(Get-WauUninstallAddonWingetCandidatePaths)
        ($c -join "`n") | Should -Match 'DesktopAppInstaller|WindowsApps\\winget\.exe|WindowsApps/winget\.exe'
    }
}

Describe 'Removal presence and product keys' {
    It 'treats empty ARP, Appx, and winget fixtures as not installed' {
        Test-WauUninstallAddonRemovalAppPresent -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() |
            Should -BeFalse
        Test-WauUninstallAddonRemovalAppPresent -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' -NameQuery 'Mozilla Firefox' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() |
            Should -BeFalse
    }

    It 'detects WinRAR from ARP or winget list' {
        $arp = @([pscustomobject]@{ DisplayName = 'WinRAR 7.01 (64-bit)' })
        Test-WauUninstallAddonRemovalAppPresent -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
            -UseArpEntries -ArpEntries $arp -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() |
            Should -BeTrue

        $rows = @(ConvertFrom-WauUninstallAddonWingetListText -Text $script:SampleList)
        Test-WauUninstallAddonRemovalAppPresent -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' -NameQuery 'WinRAR' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $rows |
            Should -BeTrue
    }

    It 'detects Store Firefox from MSIX winget id and Appx' {
        $rows = @(ConvertFrom-WauUninstallAddonWingetListText -Text $script:SampleList)
        $left = @(Get-WauUninstallAddonRemainingInstalls -Id '9NZVDKPMR9RD' -DisplayNameMatch 'Mozilla Firefox' `
                -AppxName 'Mozilla.Firefox' -PackageFamilyName 'Mozilla.Firefox_n80bbvh6b1yt2' -NameQuery 'Mozilla Firefox' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $rows)
        ($left -join ' ') | Should -Match 'MSIX\\Mozilla\.Firefox_'

        $appx = @([pscustomobject]@{
                Name              = 'Mozilla.Firefox'
                PackageFamilyName = 'Mozilla.Firefox_n80bbvh6b1yt2'
                PackageFullName   = 'Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
            })
        Test-WauUninstallAddonRemovalAppPresent -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' -NameQuery 'Mozilla Firefox' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages $appx -UseWingetPackages -WingetPackages @() |
            Should -BeTrue
    }

    It 'does not treat Firefox ESR ARP as classic Mozilla Firefox' {
        $arp = @([pscustomobject]@{ DisplayName = 'Mozilla Firefox ESR 128.7.0 (x64 en-US)' })
        Test-WauUninstallAddonRemovalAppPresent -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' -NameQuery 'Mozilla Firefox' `
            -UseArpEntries -ArpEntries $arp -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() |
            Should -BeFalse
        Test-WauUninstallAddonRemovalAppPresent -Id 'Mozilla.Firefox.ESR' -DisplayNameMatch 'Firefox ESR' -NameQuery 'Firefox ESR' `
            -UseArpEntries -ArpEntries $arp -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages @() |
            Should -BeTrue
    }

    It 'maps classic, Store, and MSIX Firefox to one product and keeps ESR separate' {
        Get-WauUninstallAddonRemovalProductKey -Id 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' | Should -Be 'Mozilla.Firefox'
        Get-WauUninstallAddonRemovalProductKey -Id '9NZVDKPMR9RD' -AppxName 'Mozilla.Firefox' -DisplayNameMatch 'Mozilla Firefox' | Should -Be 'Mozilla.Firefox'
        Get-WauUninstallAddonRemovalProductKey -Id 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2' | Should -Be 'Mozilla.Firefox'
        Get-WauUninstallAddonRemovalProductKey -Id 'Mozilla.Firefox.ESR' -DisplayNameMatch 'Firefox ESR' | Should -Be 'Mozilla.Firefox.ESR'
        Get-WauUninstallAddonRemovalProductKey -Id 'RARLab.WinRAR' -DisplayNameMatch 'WinRAR' | Should -Be 'RARLab.WinRAR'
        Get-WauUninstallAddonRemovalProductKey -Id 'Adobe.Acrobat.Reader.64-bit' | Should -Be 'Adobe.Acrobat.Reader.64-bit'
        Get-WauUninstallAddonRemovalProductKey -Id 'XPDP273C0XHQH2' -AppxName 'AdobeAcrobatReaderCoreApp' | Should -Be 'Adobe.Acrobat.Reader.64-bit'
        Get-WauUninstallAddonRemovalProductKey -Id 'MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw' | Should -Be 'Adobe.Acrobat.Reader.64-bit'
        Get-WauUninstallAddonRemovalProductKey -Id 'Adobe.ExpressPhotos' | Should -Be 'Adobe.ExpressPhotos'
    }

    It 'detects Store Acrobat Reader from truncated MSIX id and Appx' {
        $truncated = @(ConvertFrom-WauUninstallAddonWingetListText -Text @'
Name                           Id                                                                 Version      Source
------------------------------------------------------------------------------------------------------------------------
Adobe Acrobat                  MSIX\AdobeAcrobatReaderCoreAp...                                    24.005.20320
'@)
        $left = @(Get-WauUninstallAddonRemainingInstalls -Id 'XPDP273C0XHQH2' -DisplayNameMatch 'AdobeAcrobatReaderCoreApp' `
                -AppxName 'AdobeAcrobatReaderCoreApp' -PackageFamilyName 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw' `
                -NameQuery 'AdobeAcrobatReaderCoreAp' `
                -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages @() -UseWingetPackages -WingetPackages $truncated)
        ($left -join ' ') | Should -Match 'AdobeAcrobatReaderCoreAp'

        $appx = @([pscustomobject]@{
                Name              = 'AdobeAcrobatReaderCoreApp'
                PackageFamilyName = 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw'
                PackageFullName   = 'AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw'
            })
        Test-WauUninstallAddonRemovalAppPresent -Id 'XPDP273C0XHQH2' -DisplayNameMatch 'AdobeAcrobatReaderCoreApp' `
            -AppxName 'AdobeAcrobatReaderCoreApp' -PackageFamilyName 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw' `
            -NameQuery 'AdobeAcrobatReaderCoreAp' `
            -UseArpEntries -ArpEntries @() -UseAppxPackages -AppxPackages $appx -UseWingetPackages -WingetPackages @() |
            Should -BeTrue
    }
}

Describe 'Remove-UnwantedApps skip and toast policy' {
    It 'skips absent apps before uninstall and toasts only after successful removal' {
        $scriptPath = Join-Path $script:Root 'scripts/Remove-UnwantedApps.ps1'
        $text = Get-Content -LiteralPath $scriptPath -Raw
        $text | Should -Match 'not installed \(ARP/winget/Appx\); skip'
        $text | Should -Match 'Get-WauUninstallAddonRemainingInstalls'
        $text | Should -Match 'MessageAfter'
        $text | Should -Match 'already notified'
        $text | Should -Not -Match 'notify-before'
        $text | Should -Not -Match 'MessageBefore'
        $skipIdx = $text.IndexOf('not installed (ARP/winget/Appx); skip')
        $processIdx = $text.IndexOf('Processing $id (silent)')
        $uninstallIdx = $text.IndexOf('Uninstall-WauUninstallAddonFirefoxSilent')
        $afterIdx = $text.IndexOf('MessageAfter')
        $skipIdx | Should -BeGreaterThan 0
        $processIdx | Should -BeGreaterThan $skipIdx
        $uninstallIdx | Should -BeGreaterThan $processIdx
        $afterIdx | Should -BeGreaterThan $uninstallIdx
    }
}
