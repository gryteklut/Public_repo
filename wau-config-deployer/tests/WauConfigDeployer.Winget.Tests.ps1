#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WauConfigDeployer.Paths.ps1')
    . (Join-Path $root 'Shared/WauConfigDeployer.Winget.ps1')
    $script:Root = $root
    $script:WingetPs1 = Join-Path $root 'Shared/WauConfigDeployer.Winget.ps1'
}

Describe 'Test-WauConfigDeployerWingetHealthy' {
    It 'returns false when OS is not Windows_NT' {
        $prev = $env:OS
        $env:OS = 'Linux'
        try {
            Test-WauConfigDeployerWingetHealthy | Should -BeFalse
        }
        finally { $env:OS = $prev }
    }

    It 'returns false when no App Installer winget.exe is present' {
        $prevOs = $env:OS
        $prevPf = $env:ProgramFiles
        $env:OS = 'Windows_NT'
        # Point at an empty tree so the probe finds no DesktopAppInstaller winget.exe.
        $env:ProgramFiles = [string]$TestDrive
        New-Item -ItemType Directory -Path (Join-Path $TestDrive 'WindowsApps') -Force | Out-Null
        Mock Get-Command { $null }
        try {
            Test-WauConfigDeployerWingetHealthy | Should -BeFalse
        }
        finally {
            $env:OS = $prevOs
            $env:ProgramFiles = $prevPf
        }
    }
}

Describe 'Repair-WauConfigDeployerWinget' {
    It 'returns false when OS is not Windows_NT' {
        $prev = $env:OS
        $env:OS = 'Linux'
        try {
            Repair-WauConfigDeployerWinget | Should -BeFalse
        }
        finally { $env:OS = $prev }
    }

    It 're-registers App Installer when the package is present' {
        $prevOs = $env:OS
        $prevTemp = $env:TEMP
        $env:OS = 'Windows_NT'
        $env:TEMP = [string]$TestDrive
        $script:ManifestDir = Join-Path $TestDrive 'DesktopAppInstaller'
        New-Item -ItemType Directory -Path $script:ManifestDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:ManifestDir 'AppxManifest.xml') -Value '<Package/>'
        $script:RegisterCalls = New-Object System.Collections.Generic.List[string]
        $script:WarCalls = 0
        function global:Get-AppxPackage {
            param($Name, [switch]$AllUsers)
            [pscustomobject]@{ Version = [version]'1.30.0.0'; InstallLocation = $script:ManifestDir }
        }
        function global:Add-AppxPackage {
            param($Register, $Path, [switch]$DisableDevelopmentMode)
            if ($Register) { [void]$script:RegisterCalls.Add([string]$Register) }
            elseif ($Path) { [void]$script:RegisterCalls.Add('bundle:' + [string]$Path) }
        }
        function global:Invoke-WebRequest {
            param($Uri, $OutFile, [switch]$UseBasicParsing)
            Set-Content -LiteralPath $OutFile -Value 'x'
        }
        function global:Start-Process {
            param($FilePath, $ArgumentList, [switch]$Wait, [switch]$PassThru)
            $script:WarCalls++
            return [pscustomobject]@{ ExitCode = 0 }
        }
        try {
            Mock Test-WauConfigDeployerWingetHealthy { $script:RegisterCalls.Count -gt 0 }
            Repair-WauConfigDeployerWinget | Should -BeTrue
            $script:RegisterCalls.Count | Should -BeGreaterThan 0
            $script:RegisterCalls[0] | Should -Match 'AppxManifest\.xml'
            $script:WarCalls | Should -Be 0
        }
        finally {
            $env:OS = $prevOs
            $env:TEMP = $prevTemp
            Remove-Item function:global:Get-AppxPackage -ErrorAction SilentlyContinue
            Remove-Item function:global:Add-AppxPackage -ErrorAction SilentlyContinue
            Remove-Item function:global:Invoke-WebRequest -ErrorAction SilentlyContinue
            Remove-Item function:global:Start-Process -ErrorAction SilentlyContinue
        }
    }

    It 'installs WAR 1.8 quietly only when register fails for missing dependency' {
        $prevOs = $env:OS
        $prevTemp = $env:TEMP
        $env:OS = 'Windows_NT'
        $env:TEMP = [string]$TestDrive
        $script:ManifestDir = Join-Path $TestDrive 'DesktopAppInstaller-dep'
        New-Item -ItemType Directory -Path $script:ManifestDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:ManifestDir 'AppxManifest.xml') -Value '<Package/>'
        $script:WarArgs = @()
        $script:RegisterAttempt = 0
        function global:Get-AppxPackage {
            param($Name, [switch]$AllUsers)
            [pscustomobject]@{ Version = [version]'1.30.0.0'; InstallLocation = $script:ManifestDir }
        }
        function global:Add-AppxPackage {
            param($Register, $Path, [switch]$DisableDevelopmentMode)
            $script:RegisterAttempt++
            if ($script:RegisterAttempt -eq 1) {
                throw 'Deployment failed with HRESULT: 0x80073CF3. WindowsAppRuntime.1.8 not found.'
            }
        }
        function global:Invoke-WebRequest {
            param($Uri, $OutFile, [switch]$UseBasicParsing)
            Set-Content -LiteralPath $OutFile -Value 'x'
        }
        function global:Start-Process {
            param($FilePath, $ArgumentList, [switch]$Wait, [switch]$PassThru)
            $script:WarArgs = @($ArgumentList)
            return [pscustomobject]@{ ExitCode = 0 }
        }
        try {
            Mock Test-WauConfigDeployerWingetHealthy { $script:RegisterAttempt -ge 2 }
            Repair-WauConfigDeployerWinget | Should -BeTrue
            $script:RegisterAttempt | Should -Be 2
            $script:WarArgs | Should -Contain '-q'
        }
        finally {
            $env:OS = $prevOs
            $env:TEMP = $prevTemp
            Remove-Item function:global:Get-AppxPackage -ErrorAction SilentlyContinue
            Remove-Item function:global:Add-AppxPackage -ErrorAction SilentlyContinue
            Remove-Item function:global:Invoke-WebRequest -ErrorAction SilentlyContinue
            Remove-Item function:global:Start-Process -ErrorAction SilentlyContinue
        }
    }

    It 'documents aka.ms App Installer reinstall and WAR 1.8 URLs in English comments' {
        $text = Get-Content -LiteralPath $script:WingetPs1 -Raw
        $text | Should -Match 'aka\.ms/getwinget'
        $text | Should -Match 'windowsappsdk/1\.8/latest/windowsappruntimeinstall-x64\.exe'
        $text | Should -Match 'WAR 1\.8 quiet only if register needs it'
    }
}

Describe 'Install-StockWau winget failsafe hook' {
    It 'dot-sources Winget.ps1 and probes after MSI / prereqs before Deploy continues' {
        $path = Join-Path $script:Root 'scripts/Install-StockWau.ps1'
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match 'WauConfigDeployer\.Winget\.ps1'
        $text | Should -Match 'Test-WauConfigDeployerWingetHealthy'
        $text | Should -Match 'Repair-WauConfigDeployerWinget'
        $text | Should -Match 'Winget unhealthy after prereqs'
        $failIdx = $text.IndexOf('Winget unhealthy after prereqs')
        $doneIdx = $text.IndexOf('Stock WAU MSI install step finished')
        $failIdx | Should -BeGreaterThan 0
        $doneIdx | Should -BeGreaterThan $failIdx
    }
}

Describe 'Winget failsafe size' {
    It 'keeps Shared/WauConfigDeployer.Winget.ps1 thin (~40-65 lines)' {
        $n = @(Get-Content -LiteralPath $script:WingetPs1).Count
        $n | Should -BeLessOrEqual 65
        $n | Should -BeGreaterThan 35
    }
}
