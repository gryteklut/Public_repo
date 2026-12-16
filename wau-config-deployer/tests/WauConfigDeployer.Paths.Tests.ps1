#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WauConfigDeployer.Paths.ps1')

    $bootstrap = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts/Bootstrap-WauConfigDeployer.ps1'), [ref]$null, [ref]$null)
    $bootstrap.FindAll({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -in @('Test-WauConfigDeployerPackageRoot', 'Find-PackageRoot') }, $false) |
        ForEach-Object { . ([scriptblock]::Create($_.Extent.Text)) }

    $script:IcaclsCalls = New-Object System.Collections.Generic.List[object]
    function global:icacls.exe { $script:IcaclsCalls.Add(@($args)); $global:LASTEXITCODE = 0 }

    function New-FakePackage([string]$Path) {
        New-Item -ItemType Directory -Path (Join-Path $Path 'scripts') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $Path 'version.json') -Value '{}'
        Set-Content -LiteralPath (Join-Path $Path 'scripts/Install-StockWau.ps1') -Value ''
    }
}

AfterAll {
    Remove-Item -LiteralPath 'function:global:icacls.exe' -ErrorAction SilentlyContinue
}

Describe 'New-WauConfigDeployerSecureDirectory' {
    BeforeEach {
        $script:IcaclsCalls.Clear()
        $script:Dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    }

    It 'sets owner Administrators, then replaces the ACL without /T' {
        New-WauConfigDeployerSecureDirectory -Path $script:Dir
        Test-Path -LiteralPath $script:Dir -PathType Container | Should -BeTrue
        $script:IcaclsCalls.Count | Should -Be 2
        ($script:IcaclsCalls[0] -join ' ') | Should -Be "$($script:Dir) /setowner *S-1-5-32-544 /C /Q"
        ($script:IcaclsCalls[1] -join ' ') | Should -Be "$($script:Dir) /inheritance:r /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)F *S-1-5-32-545:(OI)(CI)RX /C /Q"
        @($script:IcaclsCalls | ForEach-Object { $_ }) | Should -Not -Contain '/T'
    }

    It 'keeps existing content by default and clears it with -Empty' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        Set-Content -LiteralPath (Join-Path $script:Dir 'planted.ps1') -Value 'x'
        New-WauConfigDeployerSecureDirectory -Path $script:Dir
        Test-Path -LiteralPath (Join-Path $script:Dir 'planted.ps1') | Should -BeTrue
        New-WauConfigDeployerSecureDirectory -Path $script:Dir -Empty
        Test-Path -LiteralPath (Join-Path $script:Dir 'planted.ps1') | Should -BeFalse
        Test-Path -LiteralPath $script:Dir -PathType Container | Should -BeTrue
    }

    It 'replaces a planted link instead of following it' {
        $target = Join-Path $TestDrive ('target-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $target | Out-Null
        Set-Content -LiteralPath (Join-Path $target 'keep.txt') -Value 'x'
        New-Item -ItemType SymbolicLink -Path $script:Dir -Target $target | Out-Null
        New-WauConfigDeployerSecureDirectory -Path $script:Dir -Empty
        (Get-Item -LiteralPath $script:Dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint | Should -Be 0
        Test-Path -LiteralPath (Join-Path $target 'keep.txt') | Should -BeTrue
    }
}

Describe 'WAU installed version helpers' {
    It 'Test-WauConfigDeployerWauVersionAtLeast compares semantic versions' {
        Test-WauConfigDeployerWauVersionAtLeast -Installed '2.13.0' -Required '2.12.0' | Should -BeTrue
        Test-WauConfigDeployerWauVersionAtLeast -Installed '2.12.0' -Required '2.12.0' | Should -BeTrue
        Test-WauConfigDeployerWauVersionAtLeast -Installed '2.11.9' -Required '2.12.0' | Should -BeFalse
        Test-WauConfigDeployerWauVersionAtLeast -Installed '' -Required '2.12.0' | Should -BeFalse
        Test-WauConfigDeployerWauVersionAtLeast -Installed $null -Required '2.12.0' | Should -BeFalse
    }

    It 'Get-WauConfigDeployerInstalledWauVersion returns null on non-Windows' {
        if ($env:OS -eq 'Windows_NT') {
            Set-ItResult -Skipped -Because 'Linux CI has no WAU registry'
            return
        }
        Get-WauConfigDeployerInstalledWauVersion | Should -BeNullOrEmpty
    }
}

Describe 'Resolve-WauConfigDeployerPackageRoot' {
    BeforeEach {
        $script:Pkg = Join-Path $TestDrive ('pkg-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $script:Pkg 'scripts') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:Pkg 'version.json') -Value '{"packageVersion":"0.0.0"}'
    }

    It 'resolves from -ScriptRoot under scripts\' {
        $scripts = Join-Path $script:Pkg 'scripts'
        Resolve-WauConfigDeployerPackageRoot -ScriptRoot $scripts | Should -Be (Resolve-Path $script:Pkg).Path
    }

    It 'resolves explicit -PackageRoot' {
        Resolve-WauConfigDeployerPackageRoot -PackageRoot $script:Pkg | Should -Be (Resolve-Path $script:Pkg).Path
    }

    It 'throws when version.json is missing' {
        { Resolve-WauConfigDeployerPackageRoot -ScriptRoot $script:Pkg } | Should -Throw
    }
}

Describe 'Write-WauConfigDeployerLog' {
    It 'appends to a log file when LogPath is set' {
        $log = Join-Path $TestDrive 'deploy.log'
        Write-WauConfigDeployerLog 'hello' -Level 'INFO' -LogPath $log
        Get-Content -LiteralPath $log -Raw | Should -Match 'hello'
    }
}

Describe 'Bootstrap Find-PackageRoot' {
    BeforeEach {
        $script:Extract = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:Extract | Out-Null
    }

    It 'finds the package at the extract root' {
        New-FakePackage $script:Extract
        Find-PackageRoot -Root $script:Extract -PreferName 'wau-config-deployer' | Should -Be (Resolve-Path $script:Extract).Path
    }

    It 'finds <extract>\wau-config-deployer' {
        New-FakePackage (Join-Path $script:Extract 'wau-config-deployer')
        New-Item -ItemType Directory -Path (Join-Path $script:Extract 'other') | Out-Null
        Find-PackageRoot -Root $script:Extract -PreferName 'wau-config-deployer' | Should -Match 'wau-config-deployer$'
    }

    It 'finds <extract>\<single top folder>\wau-config-deployer (GitHub archive)' {
        New-FakePackage (Join-Path $script:Extract 'Public_repo-main/wau-config-deployer')
        Find-PackageRoot -Root $script:Extract -PreferName 'wau-config-deployer' | Should -Match 'Public_repo-main.wau-config-deployer$'
    }

    It 'ignores deeper copies and multiple top folders' {
        New-FakePackage (Join-Path $script:Extract 'a/b/wau-config-deployer')
        Find-PackageRoot -Root $script:Extract -PreferName 'wau-config-deployer' | Should -BeNullOrEmpty
        New-FakePackage (Join-Path $script:Extract 'c/wau-config-deployer')
        Find-PackageRoot -Root $script:Extract -PreferName 'wau-config-deployer' | Should -BeNullOrEmpty
    }
}
