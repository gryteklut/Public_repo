#Requires -Version 7.0
# Pester 5 tests — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WingetPatching.Paths.ps1')
    . (Join-Path $root 'Shared/WingetPatching.Config.ps1')

    $script:TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("wp-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:TestRoot -Force | Out-Null
    $paths = [pscustomobject]@{
        PolicyRoot       = $script:TestRoot
        ConfigPath       = Join-Path $script:TestRoot 'config.json'
        StatusPath       = Join-Path $script:TestRoot 'status.json'
        LogDirectory     = Join-Path $script:TestRoot 'logs'
        WauInstallDir    = Join-Path $script:TestRoot 'WAU'
        ExcludedAppsPath = Join-Path $script:TestRoot 'WAU/excluded_apps.txt'
        ModsDirectory    = Join-Path $script:TestRoot 'WAU/mods'
        WauTaskPath      = '\WAU\'
        WauTaskName      = 'Winget-AutoUpdate'
        WauUserTaskName  = 'Winget-AutoUpdate-UserContext'
    }
    Set-WingetPatchingPathBag -PathBag $paths
}

AfterAll {
    Reset-WingetPatchingPathBag
    if (Test-Path -LiteralPath $script:TestRoot) {
        Remove-Item -LiteralPath $script:TestRoot -Recurse -Force
    }
}

Describe 'WingetPatching config' {
    It 'parses sample config.json from package' {
        $sample = Join-Path (Split-Path -Parent $PSScriptRoot) 'config/config.json'
        $cfg = Read-WingetPatchingConfig -Path $sample
        $v = Test-WingetPatchingConfig -Config $cfg
        $v.IsValid | Should -BeTrue
        $cfg.ring | Should -Be 'pilot'
        # Default policy excludes Git.Git (WAU silent upgrade risk on agent VMs).
        @( $cfg.excludedApps ) | Should -Contain 'Git.Git'
        (Get-WingetPatchingPaused -Config $cfg) | Should -BeFalse
        $cfg.updateMode | Should -Be 'all'
        @($cfg.includedApps).Count | Should -Be 0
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
        $v = Test-WingetPatchingConfig -Config $cfg
        $v.IsValid | Should -BeFalse
        ($v.Errors -join ' ') | Should -Match 'includedApps'
    }

    It 'accepts updateMode=selected with includedApps' {
        $cfg = @{
            schemaVersion = 1
            configVersion = 1
            paused        = $false
            excludedApps  = @()
            updateMode    = 'selected'
            includedApps  = @('Vendor.App')
        }
        $v = Test-WingetPatchingConfig -Config $cfg
        $v.IsValid | Should -BeTrue
        $plain = ConvertTo-WingetPatchingConfigPlainHashtable -Config $cfg
        $plain.updateMode | Should -Be 'selected'
        @($plain.includedApps)[0] | Should -Be 'Vendor.App'
        $plain.mode | Should -Be 'allowlist'
    }

    It 'rejects missing required fields' {
        $cfg = @{ schemaVersion = 1 }
        $v = Test-WingetPatchingConfig -Config $cfg
        $v.IsValid | Should -BeFalse
        ($v.Errors -join ' ') | Should -Match 'paused'
    }

    It 'generates exclude list header and default Git.Git entry from sample config' {
        $cfg = Read-WingetPatchingConfig -Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'config/config.json')
        $content = Get-WingetPatchingExcludedAppsContent -Config $cfg
        $content | Should -Match 'GENERATED'
        $content | Should -Match 'Team edits config.json only'
        $content | Should -Match 'Git\.Git'
        ($content -split "`n" | Where-Object { $_ -match '^\s*[^#\s]' }).Count | Should -BeGreaterOrEqual 1
    }

    It 'generates empty exclude list with header comments when excludedApps is empty' {
        $cfg = @{
            schemaVersion = 1
            configVersion = 1
            paused        = $false
            excludedApps  = @()
        }
        $content = Get-WingetPatchingExcludedAppsContent -Config $cfg
        $content | Should -Match 'GENERATED'
        $content | Should -Match 'empty = update everything'
        ($content -split "`n" | Where-Object { $_ -match '^\s*[^#\s]' }).Count | Should -Be 0
    }

    It 'writes excluded app IDs from config' {
        $cfg = @{
            schemaVersion = 1
            configVersion = 3
            paused        = $false
            excludedApps  = @('Vendor.App', 'Other.Thing*')
        }
        $path = (Get-WingetPatchingPathBag).ExcludedAppsPath
        Write-WingetPatchingExcludedAppsFile -Config $cfg -Path $path
        $raw = Get-Content -LiteralPath $path -Raw
        $raw | Should -Match 'Vendor\.App'
        $raw | Should -Match 'Other\.Thing\*'
        $raw | Should -Match 'configVersion=3'
    }

    It 'normalizes single-element excludedApps JSON array (PS 5.1 unwrap)' {
        $paths = Get-WingetPatchingPathBag
        # Literal single-element array in file; PS 5.1 ConvertFrom-Json may yield a string.
        Set-Content -LiteralPath $paths.ConfigPath -Value '{"schemaVersion":1,"configVersion":4,"paused":false,"excludedApps":["Vendor.OnlyOne"]}' -Encoding utf8
        $cfg = Read-WingetPatchingConfig -Path $paths.ConfigPath
        $v = Test-WingetPatchingConfig -Config $cfg
        $v.IsValid | Should -BeTrue
        @($cfg.excludedApps).Count | Should -Be 1
        @($cfg.excludedApps)[0] | Should -Be 'Vendor.OnlyOne'
        $content = Get-WingetPatchingExcludedAppsContent -Config $cfg
        $content | Should -Match 'Vendor\.OnlyOne'
        ($content -split "`n" | Where-Object { $_ -match 'Vendor\.OnlyOne' }).Count | Should -Be 1
    }

    It 'detects paused=true and prep skips upgrades' {
        $paths = Get-WingetPatchingPathBag
        $cfgObj = @{
            schemaVersion = 1
            configVersion = 2
            paused        = $true
            excludedApps  = @()
            ring          = 'pilot'
        }
        $cfgObj | ConvertTo-Json | Set-Content -LiteralPath $paths.ConfigPath -Encoding utf8
        $prep = Invoke-WingetPatchingConfigPrep -ConfigPath $paths.ConfigPath -ExcludedAppsPath $paths.ExcludedAppsPath
        $prep.Ok | Should -BeTrue
        $prep.Paused | Should -BeTrue
        $prep.ShouldUpgrade | Should -BeFalse
        $prep.Reason | Should -Be 'Paused'
    }

    It 'prep fails closed on invalid JSON file' {
        $paths = Get-WingetPatchingPathBag
        Set-Content -LiteralPath $paths.ConfigPath -Value '{ not json' -Encoding utf8
        { Read-WingetPatchingConfig -Path $paths.ConfigPath } | Should -Throw
    }

    It 'prep returns ConfigInvalid when validation fails' {
        $paths = Get-WingetPatchingPathBag
        @{ schemaVersion = 1; configVersion = 1; paused = $false } | ConvertTo-Json |
            Set-Content -LiteralPath $paths.ConfigPath -Encoding utf8
        # missing excludedApps
        $prep = Invoke-WingetPatchingConfigPrep -ConfigPath $paths.ConfigPath -ExcludedAppsPath $paths.ExcludedAppsPath
        $prep.Ok | Should -BeFalse
        $prep.ShouldUpgrade | Should -BeFalse
        $prep.Reason | Should -Be 'ConfigInvalid'
    }

    It 'status object has required shape' {
        $cfg = @{
            schemaVersion = 1
            configVersion = 9
            paused        = $false
            excludedApps  = @('A.B')
            ring          = 'pilot'
        }
        $status = Get-WingetPatchingStatusObject -Config $cfg -RunResult Success -Message 't' -PackageVersion '1.0.0'
        $status.SchemaVersion | Should -Be 1
        $status.RunResult | Should -Be 'Success'
        $status.ConfigVersion | Should -Be 9
        $status.ExcludedAppsCount | Should -Be 1
        $status.Contains('LastRunUtc') | Should -BeTrue
        $status.Contains('OutdatedNonExcludedCount') | Should -BeTrue

        $path = (Get-WingetPatchingPathBag).StatusPath
        Write-WingetPatchingStatusFile -Status $status -Path $path
        $round = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $round.RunResult | Should -Be 'Success'
        $round.Ring | Should -Be 'pilot'
    }

    It 'Abort JSON is valid for WAU mods contract' {
        $json = Get-WingetPatchingWauAbortJson -Message 'paused'
        $obj = $json | ConvertFrom-Json
        $obj.Action | Should -Be 'Abort'
        $obj.Message | Should -Match 'paused'
    }

    It 'parses KeePass seriesMaps from sample config' {
        $sample = Join-Path (Split-Path -Parent $PSScriptRoot) 'config/config.json'
        $cfg = Read-WingetPatchingConfig -Path $sample
        $maps = @(Get-WingetPatchingSeriesMaps -Config $cfg)
        $maps.Count | Should -BeGreaterThan 0
        $maps[0].FromId | Should -Be 'DominikReichl.KeePass'
        $maps[0].ToId | Should -Be 'DominikReichl.KeePass.Classic'
        $maps[0].WhenMajor | Should -Be 1
        $maps[0].DisplayNameMatch | Should -Be 'KeePass'
    }

    It 'rejects seriesMaps without fromId/toId' {
        $cfg = @{
            schemaVersion = 1
            configVersion = 1
            paused        = $false
            excludedApps  = @()
            seriesMaps    = @(@{ fromId = 'A.B' })
        }
        $v = Test-WingetPatchingConfig -Config $cfg
        $v.IsValid | Should -BeFalse
        ($v.Errors -join ' ') | Should -Match 'seriesMaps'
    }

    It 'config plain hashtable round-trip keeps seriesMaps' {
        $sample = Join-Path (Split-Path -Parent $PSScriptRoot) 'config/config.json'
        $cfg = Read-WingetPatchingConfig -Path $sample
        $plain = ConvertTo-WingetPatchingConfigPlainHashtable -Config $cfg
        @($plain.seriesMaps).Count | Should -BeGreaterThan 0
        @($plain.seriesMaps)[0].fromId | Should -Be 'DominikReichl.KeePass'
        @($plain.seriesMaps)[0].toId | Should -Be 'DominikReichl.KeePass.Classic'
    }

    It 'Get-WingetPatchingVersionMajor parses leading integer' {
        (Get-WingetPatchingVersionMajor -Version '1.40') | Should -Be 1
        (Get-WingetPatchingVersionMajor -Version '2.62.0') | Should -Be 2
        (Get-WingetPatchingVersionMajor -Version '') | Should -Be $null
    }
}

Describe 'Resolve-WingetPatchingPackageRoot' {
    It 'resolves when PackageRoot points at the package folder' {
        $pkg = Split-Path -Parent $PSScriptRoot
        $resolved = Resolve-WingetPatchingPackageRoot -PackageRoot $pkg
        $resolved | Should -Be (Resolve-Path -LiteralPath $pkg).Path
        Test-Path -LiteralPath (Join-Path $resolved 'version.json') | Should -BeTrue
    }

    It 'resolves when ScriptRoot is the scripts folder (parent has version.json)' {
        $pkg = Split-Path -Parent $PSScriptRoot
        $scripts = Join-Path $pkg 'scripts'
        $resolved = Resolve-WingetPatchingPackageRoot -PackageRoot '' -ScriptRoot $scripts
        $resolved | Should -Be (Resolve-Path -LiteralPath $pkg).Path
    }

    It 'resolves via InvocationPath when ScriptRoot is empty (PS 5.1 -File case)' {
        $pkg = Split-Path -Parent $PSScriptRoot
        $install = Join-Path $pkg 'scripts/Install-WingetPatching.ps1'
        $resolved = Resolve-WingetPatchingPackageRoot -PackageRoot '' -ScriptRoot '' -InvocationPath $install
        $resolved | Should -Be (Resolve-Path -LiteralPath $pkg).Path
    }

    It 'resolves via PSCommandPath when ScriptRoot and InvocationPath are empty' {
        $pkg = Split-Path -Parent $PSScriptRoot
        $install = Join-Path $pkg 'scripts/Install-WingetPatching.ps1'
        $resolved = Resolve-WingetPatchingPackageRoot -PackageRoot '' -ScriptRoot '' -InvocationPath '' -CommandPath $install
        $resolved | Should -Be (Resolve-Path -LiteralPath $pkg).Path
    }

    It 'throws a clear error when version.json cannot be found' {
        $missing = Join-Path ([System.IO.Path]::GetTempPath()) ("wp-missing-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $missing -Force | Out-Null
        try {
            { Resolve-WingetPatchingPackageRoot -PackageRoot $missing -ScriptRoot $missing -CurrentDirectory $missing } |
                Should -Throw -ExpectedMessage '*version.json*'
        }
        finally {
            Remove-Item -LiteralPath $missing -Recurse -Force
        }
    }
}

Describe 'Resolve-WingetPatchingWauInstallDir' {
    It 'prefers a Preferred directory that contains winget-upgrade.ps1' {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("wau-pref-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            Set-Content -LiteralPath (Join-Path $dir 'winget-upgrade.ps1') -Value '# stub' -Encoding utf8
            $resolved = Resolve-WingetPatchingWauInstallDir -Preferred $dir
            $resolved | Should -Be $dir.TrimEnd('\', '/')
            (Test-WingetPatchingWauInstallDir -Path $resolved) | Should -BeTrue
        }
        finally {
            Remove-Item -LiteralPath $dir -Recurse -Force
        }
    }

    It 'falls back to Program Files path when Preferred is empty/missing marker' {
        $resolved = Resolve-WingetPatchingWauInstallDir -Preferred ''
        $resolved | Should -Match 'Winget-AutoUpdate'
    }

    It 'default path bag includes WauTaskPath \\WAU\\' {
        Reset-WingetPatchingPathBag
        $bag = Get-WingetPatchingDefaultPathBag
        $bag.WauTaskPath | Should -Be '\WAU\'
        $bag.WauTaskName | Should -Be 'Winget-AutoUpdate'
        # restore test override
        $paths = [pscustomobject]@{
            PolicyRoot       = $script:TestRoot
            ConfigPath       = Join-Path $script:TestRoot 'config.json'
            StatusPath       = Join-Path $script:TestRoot 'status.json'
            LogDirectory     = Join-Path $script:TestRoot 'logs'
            WauInstallDir    = Join-Path $script:TestRoot 'WAU'
            ExcludedAppsPath = Join-Path $script:TestRoot 'WAU/excluded_apps.txt'
            ModsDirectory    = Join-Path $script:TestRoot 'WAU/mods'
            WauTaskPath      = '\WAU\'
            WauTaskName      = 'Winget-AutoUpdate'
            WauUserTaskName  = 'Winget-AutoUpdate-UserContext'
        }
        Set-WingetPatchingPathBag -PathBag $paths
    }
}
