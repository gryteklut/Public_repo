#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WauOverlay.SilentUninstall.ps1')
    $script:Root = $root
    $script:SampleList = @'
Name                           Id                                                                 Version      Source
------------------------------------------------------------------------------------------------------------------------
Mozilla Firefox                MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2                   162.0.1
Mozilla Firefox (x64 en-US)    Mozilla.Firefox                                                    135.0.1       winget
Mozilla Firefox ESR (x64 en-US) Mozilla.Firefox.ESR                                               128.7.0       winget
WinRAR 7.01 (64-bit)           RARLab.WinRAR                                                      7.01.0        winget
7-Zip 24.08 (x64)              7zip.7zip                                                          24.08         winget
'@
}

Describe 'UI watcher' {
    It 'ignores Notepad editing removal_list.json' {
        Test-WauOverlayUninstallerWindow -ProcessName 'notepad' -MainWindowTitle 'removal_list.json - Notepad' | Should -BeFalse
        Test-WauOverlayUninstallerWindow -ProcessName 'Notepad' -MainWindowTitle 'removal_list.json' | Should -BeFalse
    }

    It 'detects Firefox refresh / helper uninstall UI' {
        Test-WauOverlayUninstallerWindow -ProcessName 'helper' -MainWindowTitle 'Firefox' | Should -BeTrue
        Test-WauOverlayUninstallerWindow -ProcessName 'firefox' -MainWindowTitle 'Refresh Firefox Instead?' | Should -BeTrue
    }

    It 'does not treat a running Firefox browser window as uninstall UI' {
        Test-WauOverlayUninstallerWindow -ProcessName 'firefox' -MainWindowTitle 'Mozilla Firefox' | Should -BeFalse
    }
}

Describe 'MSIX / Store identity' {
    It 'parses Kim screenshot MSIX winget id' {
        $p = ConvertFrom-WauOverlayMsixPackageId -Id 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
        $p.Name | Should -Be 'Mozilla.Firefox'
        $p.PackageFamilyName | Should -Be 'Mozilla.Firefox_n80bbvh6b1yt2'
        $p.Version | Should -Be '162.0.1.0'
        Test-WauOverlayMsixWingetId -Id 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2' | Should -BeTrue
        Test-WauOverlayStoreProductId -Id '9NZVDKPMR9RD' | Should -BeTrue
        Get-WauOverlayKnownStoreAppxName -Id '9NZVDKPMR9RD' | Should -Be 'Mozilla.Firefox'
    }
}

Describe 'winget list name search' {
    It 'returns every Mozilla Firefox match including MSIX, not only the first hit' {
        $rows = @(ConvertFrom-WauOverlayWingetListText -Text $script:SampleList)
        $rows.Count | Should -BeGreaterThan 3
        $hits = @(Find-WauOverlayWingetListMatches -Query 'Mozilla Firefox' -Packages $rows)
        $ids = @($hits | ForEach-Object { $_.Id })
        $ids | Should -Contain 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
        $ids | Should -Contain 'Mozilla.Firefox'
        $ids | Should -Not -Contain 'Mozilla.Firefox.ESR'
        $hits.Count | Should -Be 2
    }

    It 'matches firefox substring across Store and classic rows' {
        $rows = @(ConvertFrom-WauOverlayWingetListText -Text $script:SampleList)
        $hits = @(Find-WauOverlayWingetListMatches -Query 'firefox' -Packages $rows)
        @($hits | ForEach-Object { $_.Id }) | Should -Contain 'MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2'
        @($hits | ForEach-Object { $_.Id }) | Should -Contain 'Mozilla.Firefox'
        $hits.Count | Should -BeGreaterThan 1
    }

    It 'finds WinRAR by display name' {
        $rows = @(ConvertFrom-WauOverlayWingetListText -Text $script:SampleList)
        $hits = @(Find-WauOverlayWingetListMatches -Query 'WinRAR' -Packages $rows)
        $hits.Count | Should -Be 1
        $hits[0].Id | Should -Be 'RARLab.WinRAR'
    }

    It 'unescapes Notepad++ displayNameMatch for list search' {
        ConvertFrom-WauOverlayDisplayNameQuery -DisplayNameMatch 'Notepad\+\+' | Should -Be 'Notepad++'
    }
}

Describe 'SYSTEM winget path candidates' {
    It 'includes the machine App Installer WindowsApps location' {
        $c = @(Get-WauOverlayWingetCandidatePaths)
        ($c -join "`n") | Should -Match 'DesktopAppInstaller|WindowsApps\\winget\.exe|WindowsApps/winget\.exe'
    }
}
