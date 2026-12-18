#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WauConfigDeployer.Config.ps1')
    $script:Root = $root
    $script:TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("wau-config-deployer-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:TestRoot -Force | Out-Null
}

AfterAll {
    if (Test-Path -LiteralPath $script:TestRoot) {
        Remove-Item -LiteralPath $script:TestRoot -Recurse -Force
    }
}

Describe 'WauConfigDeployer config parse' {
    It 'parses sample config.json' {
        $cfg = Read-WauConfigDeployerConfig -Path (Join-Path $script:Root 'config/config.json')
        $v = Test-WauConfigDeployerConfig -Config $cfg
        $v.IsValid | Should -BeTrue
        @($cfg.excludedApps) | Should -Contain 'Git.Git'
        @($cfg.excludedApps) | Should -Not -Contain 'Brave.Brave*'
        @($cfg.excludedApps) | Should -Contain 'Google.Chrome*'
        @($cfg.excludedApps) | Should -Contain 'Microsoft.Edge*'
        @($cfg.excludedApps) | Should -Contain 'Microsoft.Office'
        @($cfg.excludedApps) | Should -Contain 'Microsoft.OneDrive'
        @($cfg.excludedApps) | Should -Contain 'Microsoft.RemoteDesktopClient'
        @($cfg.excludedApps) | Should -Contain 'Microsoft.WindowsApp'
        @($cfg.excludedApps) | Should -Contain 'Microsoft.WindowsAppRuntime*'
        @($cfg.excludedApps) | Should -Contain 'Microsoft.VCRedist*'
        @($cfg.excludedApps) | Should -Contain 'Microsoft.Teams*'
        @($cfg.excludedApps) | Should -Not -Contain 'Opera.Opera*'
        @($cfg.excludedApps) | Should -Not -Contain 'Mozilla.Firefox*'
        @($cfg.excludedApps) | Should -Not -Contain 'Mozilla.Firefox'
        @($cfg.excludedApps) | Should -Contain 'KnifMelti.WAU-Settings-GUI'
        @($cfg.excludedApps) | Should -Contain 'Microsoft.Windows.Terminal'
        @($cfg.excludedApps) | Should -Contain 'TeamViewer.TeamViewer'
        @($cfg.excludedApps) | Should -Contain 'TeamViewer.TeamViewer.Host'
        @($cfg.excludedApps) | Should -Not -Contain 'TeamViewer.TeamViewer*'
        @($cfg.excludedApps) | Should -Not -Contain 'Romanitho.Winget-AutoUpdate'
        @($cfg.excludedApps) | Should -Not -Contain 'Adobe.Acrobat.Reader.64-bit'
        @($cfg.excludedApps) | Should -Not -Contain 'Notepad++.Notepad++'
        @($cfg.excludedApps) | Should -Not -Contain '7zip.7zip'
        @($cfg.excludedApps) | Should -Not -Contain 'RARLab.WinRAR'
        $cfg.updateMode | Should -Be 'all'
        $cfg.paused | Should -BeFalse
        [int]$cfg.configVersion | Should -Be 36
        $cfg.notificationLevel | Should -Be 'SuccessOnly'
        [bool]$cfg.simplisticShowVersions | Should -BeFalse
        $cfg.ContainsKey('removeApps') | Should -BeFalse
        $cfg.ContainsKey('ring') | Should -BeFalse
        $cfg.ContainsKey('lockMajorVersion') | Should -BeFalse
        $cfg.ContainsKey('majorLockedApps') | Should -BeFalse
        $raw = Get-Content -LiteralPath (Join-Path $script:Root 'config/config.json') -Raw
        $raw | Should -Not -Match '"removeApps"'
        $raw | Should -Not -Match '"ring"'
        $raw | Should -Not -Match '"lockMajorVersion"'
        $raw | Should -Not -Match '"majorLockedApps"'
        $raw | Should -Not -Match '"messageBefore"'
        Test-Path -LiteralPath (Join-Path $script:Root 'config/excluded_apps.txt') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Root 'config/included_apps.txt') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Root 'config/mods/README.md') | Should -BeFalse
        $removal = Get-WauConfigDeployerRemovalScheduleIntent -Config $cfg
        $removal.Frequency | Should -Be 'weekly'
        $removal.LocalTime | Should -Be '11:00:00'
        $removal.Weekday | Should -Be 'Sunday'
        $removal.AtLogon | Should -BeTrue
        $removal.Daily | Should -BeFalse
        $update = Get-WauConfigDeployerScheduleIntent -Config $cfg
        $update.Frequency | Should -Be 'weekly'
        $update.LocalTime | Should -Be '11:30:00'
        @($update.Weekday) | Should -Contain 'Sunday'
        $update.AtLogon | Should -BeTrue
        $props = Get-WauConfigDeployerMsiPropertyMap -Config $cfg
        $props.UPDATESATLOGON | Should -Be '1'
        $props.UPDATESATTIME | Should -Be '11:30:00'
    }

    It 'rejects updateMode=selected without includedApps' {
        $cfg = @{
            schemaVersion = 1
            configVersion = 1
            paused        = $false
            excludedApps  = @()
            updateMode    = 'selected'
            includedApps  = @()
        }
        $v = Test-WauConfigDeployerConfig -Config $cfg
        $v.IsValid | Should -BeFalse
        ($v.Errors -join ' ') | Should -Match 'includedApps'
    }

    It 'parses removal_list.json toast schema' {
        $list = Read-WauConfigDeployerJsonFile -Path (Join-Path $script:Root 'config/removal_list.json')
        $v = Test-WauConfigDeployerRemovalList -RemovalList $list
        $v.IsValid | Should -BeTrue
        $ids = @($list.apps | ForEach-Object { [string]$_.id })
        $ids | Should -Not -Contain 'Mozilla.Firefox'
        $ids | Should -Not -Contain '9NZVDKPMR9RD'
        $ids | Should -Not -Contain 'Mozilla.Firefox.ESR'
        $ids | Should -Contain 'RARLab.WinRAR'
        $ids | Should -Contain '7zip.7zip'
        $ids | Should -Contain 'Adobe.Acrobat.Reader.64-bit'
        $ids | Should -Contain 'XPDP273C0XHQH2'
        $ids | Should -Contain 'Adobe.ExpressPhotos'
        $rar = @($list.apps | Where-Object { $_.id -eq 'RARLab.WinRAR' })[0]
        [string]$rar.uninstallExe | Should -Be 'WinRAR\uninstall.exe'
        @($rar.silentArgs) | Should -Contain '/S'
        $npp = @($list.apps | Where-Object { $_.id -eq 'Notepad++.Notepad++' })[0]
        [string]$npp.uninstallExe | Should -Be 'Notepad++\uninstall.exe'
        $zip = @($list.apps | Where-Object { $_.id -eq '7zip.7zip' })[0]
        [string]$zip.uninstallExe | Should -Be '7-Zip\Uninstall.exe'
        $ids | Should -Not -Contain 'Microsoft.AppInstaller'
        $ids | Should -Not -Contain 'Microsoft.WindowsAppRuntime*'
        $ids | Should -Not -Contain 'Microsoft.WindowsAppRuntime.1.4'
        $ids | Should -Not -Contain 'Microsoft.VCRedist*'
        $ids | Should -Not -Contain 'Microsoft.VCRedist.2015+.x64'
        $cfg = Read-WauConfigDeployerConfig -Path (Join-Path $script:Root 'config/config.json')
        $cfg.removalNotify.title | Should -Be '{AppName}'
        $cfg.removalNotify.messageAfter | Should -Be 'Removed from your computer'
        $cfg.removalNotify.messageFail | Should -Be 'Could not be removed from your computer'
        $cfg.removalNotify.ContainsKey('messageBefore') | Should -BeFalse
    }

    It 'ignores a leftover removeApps key and still treats removal_list.json as the uninstall source' {
        $legacyPath = Join-Path $script:TestRoot 'legacy-config.json'
        $legacy = @{
            schemaVersion = 1
            configVersion = 10
            excludedApps  = @('Git.Git')
            updateMode    = 'all'
            paused        = $false
            removeApps    = @('Mozilla.Firefox', 'RARLab.WinRAR')
            seriesMaps    = @(@{ fromId = 'DominikReichl.KeePass'; toId = 'DominikReichl.KeePass.Classic' })
            schedule      = @{ frequency = 'weekly'; weekday = @('Sunday'); localTime = '11:00:00'; atLogon = $true }
        }
        $legacy | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $legacyPath -Encoding utf8
        $cfg = Read-WauConfigDeployerConfig -Path $legacyPath
        $v = Test-WauConfigDeployerConfig -Config $cfg
        $v.IsValid | Should -BeTrue
        $cfg.ContainsKey('removeApps') | Should -BeTrue
        $ids = @(Get-WauConfigDeployerExcludedIds -Config $cfg)
        $ids | Should -Contain 'Git.Git'
        $ids | Should -Contain 'DominikReichl.KeePass'
        $ids | Should -Not -Contain 'Mozilla.Firefox'
        $ids | Should -Not -Contain 'RARLab.WinRAR'
        $list = Read-WauConfigDeployerJsonFile -Path (Join-Path $script:Root 'config/removal_list.json')
        $removalIds = @($list.apps | ForEach-Object { [string]$_.id })
        $removalIds | Should -Not -Contain 'Mozilla.Firefox'
        $removalIds | Should -Contain 'RARLab.WinRAR'
    }

    It 'sample packageVersion is 0.1.36' {
        $ver = Get-Content -LiteralPath (Join-Path $script:Root 'version.json') -Raw | ConvertFrom-Json
        [string]$ver.packageVersion | Should -Be '0.1.36'
    }
}

Describe 'WAU native file generation' {
    It 'builds excluded_apps from excludedApps and KeePass series fromId, without removal ids' {
        $cfg = Read-WauConfigDeployerConfig -Path (Join-Path $script:Root 'config/config.json')
        $ids = @(Get-WauConfigDeployerExcludedIds -Config $cfg)
        $ids | Should -Contain 'Git.Git'
        $ids | Should -Contain 'DominikReichl.KeePass'
        $ids | Should -Contain 'Microsoft.Windows.Terminal'
        $ids | Should -Contain 'Microsoft.WindowsApp'
        $ids | Should -Contain 'Microsoft.WindowsAppRuntime*'
        $ids | Should -Contain 'Microsoft.VCRedist*'
        $ids | Should -Contain 'Microsoft.RemoteDesktopClient'
        $ids | Should -Contain 'KnifMelti.WAU-Settings-GUI'
        $ids | Should -Contain 'TeamViewer.TeamViewer'
        $ids | Should -Contain 'TeamViewer.TeamViewer.Host'
        $ids | Should -Not -Contain 'Mozilla.Firefox*'
        $ids | Should -Not -Contain 'Brave.Brave*'
        $ids | Should -Not -Contain 'Opera.Opera*'
        $ids | Should -Not -Contain 'TeamViewer.TeamViewer*'
        $ids | Should -Not -Contain 'Romanitho.Winget-AutoUpdate'
        $ids | Should -Not -Contain 'Mozilla.Firefox'
        $ids | Should -Not -Contain '9NZVDKPMR9RD'
        $ids | Should -Not -Contain 'RARLab.WinRAR'
        $ids | Should -Not -Contain 'Mozilla.Firefox.ESR'
        $ids | Should -Not -Contain 'Adobe.Acrobat.Reader.64-bit'
        $ids | Should -Not -Contain 'Notepad++.Notepad++'
        $ids | Should -Not -Contain '7zip.7zip'
        $ids | Should -Not -Contain 'XPDP273C0XHQH2'
        $ids | Should -Not -Contain 'Adobe.ExpressPhotos'
        $ids | Should -Not -Contain 'Microsoft.AppInstaller'
        $path = Join-Path $script:TestRoot 'excluded_apps.txt'
        $null = Write-WauConfigDeployerListFile -Path $path -Ids $ids
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match 'Git\.Git'
        $text | Should -Match 'DominikReichl\.KeePass'
        $text | Should -Match 'Microsoft\.WindowsApp'
        $text | Should -Match 'Microsoft\.WindowsAppRuntime\*'
        $text | Should -Match 'Microsoft\.VCRedist\*'
        $generated = @($text -split '\r?\n' | Where-Object { $_ })
        $generated | Should -Contain 'TeamViewer.TeamViewer'
        $generated | Should -Contain 'TeamViewer.TeamViewer.Host'
        $generated | Should -Not -Contain 'TeamViewer.TeamViewer*'
        $text | Should -Not -Match 'Mozilla\.Firefox'
        $text | Should -Not -Match 'Brave\.Brave'
        $text | Should -Not -Match 'Opera\.Opera'
        $text | Should -Not -Match 'Romanitho\.Winget-AutoUpdate'
        $text | Should -Not -Match 'RARLab\.WinRAR'
        $text | Should -Not -Match 'Adobe\.Acrobat'
    }

    It 'writes pin argument mods for pinnedApps' {
        $cfg = @{
            schemaVersion = 1
            configVersion = 1
            excludedApps  = @()
            pinnedApps    = @(@{ id = 'VideoLAN.VLC'; version = '3.0.21' })
            updateMode    = 'all'
        }
        $pins = @(Get-WauConfigDeployerPinEntries -Config $cfg)
        $pins.Count | Should -Be 1
        $mods = Join-Path $script:TestRoot 'mods'
        $written = @(Write-WauConfigDeployerPinMods -ModsDirectory $mods -Pins $pins)
        $written.Count | Should -Be 1
        (Get-Content -LiteralPath $written[0] -Raw) | Should -Match '--version 3.0.21'
    }

    It 'maps weekly Sunday schedule to WAU MSI Weekly + 11:30' {
        $cfg = Read-WauConfigDeployerConfig -Path (Join-Path $script:Root 'config/config.json')
        $intent = Get-WauConfigDeployerScheduleIntent -Config $cfg
        $intent.WauInterval | Should -Be 'Weekly'
        $intent.LocalTime | Should -Be '11:30:00'
        @($intent.Weekday) | Should -Contain 'Sunday'
        $props = Get-WauConfigDeployerMsiPropertyMap -Config $cfg
        $props.UPDATESINTERVAL | Should -Be 'Weekly'
        $props.UPDATESATTIME | Should -Be '11:30:00'
        $props.UPDATESATLOGON | Should -Be '1'
        $intent.AtLogon | Should -BeTrue
        $props.USEWHITELIST | Should -Be '0'
        $props.USERCONTEXT | Should -Be '1'
        $props.DISABLEWAUAUTOUPDATE | Should -Be '0'
        $props.NOTIFICATIONLEVEL | Should -Be 'SuccessOnly'
        $props.UPDATESATTIMEDELAY | Should -Be '02:00:00'
        (ConvertTo-WauConfigDeployerTaskDuration -Value $intent.RandomDelay) | Should -Be 'PT2H'
        (ConvertTo-WauConfigDeployerTaskDuration -Value '00:30:00') | Should -Be 'PT30M'
        (ConvertTo-WauConfigDeployerTaskDuration -Value 'PT2H') | Should -Be 'PT2H'
    }

    It 'Apply-WauConfigDeployer.ps1 enables WAU self-update in the registry' {
        $scriptPath = Join-Path $script:Root 'scripts/Apply-WauConfigDeployer.ps1'
        $text = Get-Content -LiteralPath $scriptPath -Raw
        $text | Should -Match "Name 'WAU_DisableAutoUpdate' -Value 0"
        $text | Should -Match 'Set-WauConfigDeployerSelfUpdateRegistry'
        $text | Should -Match 'Set-WauConfigDeployerLogonRegistry'
        $text | Should -Match 'Set-WauConfigDeployerPatchWeekdays'
        $text | Should -Match 'WauConfigDeployer\.WauTasks\.ps1'
        $text | Should -Match 'removal_list\.json'
        $text | Should -Not -Match 'removeApps'
        $text | Should -Not -Match 'Copied sample mod'
        $tasks = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.WauTasks.ps1') -Raw
        $tasks | Should -Match 'WAU_UpdatesAtLogon'
    }

    It 'Remove-UnwantedApps.ps1 reads removal_list.json and does not mention removeApps' {
        $scriptPath = Join-Path $script:Root 'scripts/Remove-UnwantedApps.ps1'
        $text = Get-Content -LiteralPath $scriptPath -Raw
        $text | Should -Match 'removal_list\.json'
        $text | Should -Not -Match 'removeApps'
        $text | Should -Not -Match 'Mozilla\.Firefox'
        $text | Should -Not -Match '9NZVDKPMR9RD'
    }

    It 'WauConfigDeployer.Config.ps1 does not normalize a removeApps list' {
        $scriptPath = Join-Path $script:Root 'Shared/WauConfigDeployer.Config.ps1'
        $text = Get-Content -LiteralPath $scriptPath -Raw
        $text | Should -Not -Match 'removeApps'
        $text | Should -Not -Match 'lockMajorVersion'
        $text | Should -Not -Match 'majorLockedApps'
        $text | Should -Not -Match 'Get-WauConfigDeployerMajorLockEntries'
        $text | Should -Not -Match 'Get-WauConfigDeployerRemovalIds'
    }

    It 'maps selected mode to whitelist MSI property' {
        $cfg = @{
            schemaVersion    = 1
            configVersion    = 1
            excludedApps     = @()
            updateMode       = 'selected'
            includedApps     = @('Mozilla.Firefox')
            notificationLevel = 'Full'
            schedule         = @{ frequency = 'biweekly'; weekday = @('Wednesday'); localTime = '11:00:00'; atLogon = $true }
        }
        $inc = @(Get-WauConfigDeployerIncludedIds -Config $cfg)
        $inc | Should -Contain 'Mozilla.Firefox'
        $props = Get-WauConfigDeployerMsiPropertyMap -Config $cfg
        $props.USEWHITELIST | Should -Be '1'
        $props.DISABLEWAUAUTOUPDATE | Should -Be '0'
        $props.UPDATESINTERVAL | Should -Be 'BiWeekly'
        $intent = Get-WauConfigDeployerScheduleIntent -Config $cfg
        @($intent.Weekday) | Should -Contain 'Wednesday'
    }
}

Describe 'Removal schedule intent' {
    It 'defaults to weekly Sunday 12:00 without a logon trigger' {
        $intent = Get-WauConfigDeployerRemovalScheduleIntent -Config @{ schemaVersion = 1 }
        $intent.Frequency | Should -Be 'weekly'
        $intent.LocalTime | Should -Be '12:00:00'
        $intent.Weekday | Should -Be 'Sunday'
        $intent.AtLogon | Should -BeFalse
        $intent.Daily | Should -BeFalse
    }

    It 'maps weekly Sunday 11:00 plus atLogon from sample config' {
        $cfg = Read-WauConfigDeployerConfig -Path (Join-Path $script:Root 'config/config.json')
        $intent = Get-WauConfigDeployerRemovalScheduleIntent -Config $cfg
        $intent.Frequency | Should -Be 'weekly'
        $intent.LocalTime | Should -Be '11:00:00'
        $intent.Weekday | Should -Be 'Sunday'
        $intent.AtLogon | Should -BeTrue
        $intent.Daily | Should -BeFalse
        $intent.WeeksInterval | Should -Be 1
    }

    It 'maps daily 11:00 plus atLogon to calendar and logon triggers' {
        $cfg = @{
            removalSchedule = @{
                frequency = 'daily'
                localTime = '11:00:00'
                atLogon   = $true
            }
        }
        $intent = Get-WauConfigDeployerRemovalScheduleIntent -Config $cfg
        $intent.Frequency | Should -Be 'daily'
        $intent.LocalTime | Should -Be '11:00:00'
        $intent.AtLogon | Should -BeTrue
        $intent.Daily | Should -BeTrue
    }

    It 'maps removalSchedule fortnightly to biweekly with WeeksInterval 2' {
        $intent = Get-WauConfigDeployerRemovalScheduleIntent -Config @{
            removalSchedule = @{ frequency = 'fortnightly'; weekday = @('Sunday'); localTime = '11:00:00' }
        }
        $intent.Frequency | Should -Be 'biweekly'
        $intent.WeeksInterval | Should -Be 2
    }

    It 'treats string true atLogon as enabled and false as calendar-only' {
        $on = Get-WauConfigDeployerRemovalScheduleIntent -Config @{
            removalSchedule = @{ frequency = 'daily'; localTime = '11:00:00'; atLogon = 'true' }
        }
        $on.AtLogon | Should -BeTrue
        $off = Get-WauConfigDeployerRemovalScheduleIntent -Config @{
            removalSchedule = @{ frequency = 'daily'; localTime = '11:00:00'; atLogon = $false }
        }
        $off.AtLogon | Should -BeFalse
    }

    It 'Register-RemovalTask.ps1 adds an at-logon trigger when intent.AtLogon is true' {
        $scriptPath = Join-Path $script:Root 'scripts/Register-RemovalTask.ps1'
        $text = Get-Content -LiteralPath $scriptPath -Raw
        $text | Should -Match 'Get-WauConfigDeployerRemovalScheduleIntent'
        $text | Should -Match 'New-ScheduledTaskTrigger -AtLogOn'
        $text | Should -Match 'if \(\$atLogon\)'
        $text | Should -Match '-Trigger \$triggers\.ToArray\(\)'
    }
}

Describe 'Bootstrap operator settings' {
    It 'exposes PackageZipUrl and hash settings as top-of-script defaults' {
        $scriptPath = Join-Path $script:Root 'scripts/Bootstrap-WauConfigDeployer.ps1'
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$null)
        $paramBlock = $ast.ParamBlock
        $paramBlock | Should -Not -BeNullOrEmpty
        $names = @($paramBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        $names | Should -Contain 'PackageZipUrl'
        $names | Should -Contain 'ExpectedSha256'
        $names | Should -Contain 'SkipHashCheck'

        $zip = $paramBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'PackageZipUrl' }
        $zip.DefaultValue.Extent.Text | Should -Match 'releases/download/wau-config-deployer-v'
        $text = Get-Content -LiteralPath $scriptPath -Raw
        $text | Should -Match "\[string\]\`$PackageZipUrl = 'https://github.com/gryteklut/Public_repo/releases/download/wau-config-deployer-v0\.1\.36/wau-config-deployer\.zip'"
        $text | Should -Match "\[string\]\`$ExpectedSha256 = '[a-f0-9]{64}'"
        $text | Should -Match '\[bool\]\$SkipHashCheck = \$false'
        $text | Should -Match 'Install-StockWau\.ps1'
        $text | Should -Not -Match 'raw\.githubusercontent\.com/.*/Bootstrap-WauConfigDeployer\.ps1'
        $text | Should -Not -Match 'archive/refs/heads/main\.zip'
    }
}

Describe 'PowerShell parser' {
    It 'parses every package .ps1 without errors' {
        $files = Get-ChildItem -LiteralPath $script:Root -Recurse -Filter '*.ps1' -File
        $files.Count | Should -BeGreaterThan 5
        foreach ($f in $files) {
            $tokens = $null
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
            $errors.Count | Should -Be 0 -Because "$($f.FullName) should parse"
        }
    }
}
