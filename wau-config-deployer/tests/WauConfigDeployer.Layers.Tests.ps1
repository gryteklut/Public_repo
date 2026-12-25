#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:Root 'Shared/WauConfigDeployer.Layers.ps1')
}

Describe 'Layer stamp helpers' {
    It 'writes and merges layer stamps without wiping other layers' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ('wau-layers-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        try {
            $path = Join-Path $dir 'layers.json'
            Write-WauConfigDeployerLayerStamp -Layer core -PackageVersion '0.1.36' -Path $path
            Write-WauConfigDeployerLayerStamp -Layer toastMod -PackageVersion '0.1.36' -Path $path
            Write-WauConfigDeployerLayerStamp -Layer simplistic -PackageVersion '0.1.36' -Path $path
            $got = Read-WauConfigDeployerLayers -Path $path
            [string]$got.core | Should -Be '0.1.36'
            $got.uninstallAddon | Should -BeNullOrEmpty
            [string]$got.toastMod | Should -Be '0.1.36'
            [string]$got.simplistic | Should -Be '0.1.36'
            [string]$got.updatedUtc | Should -Match '^\d{4}-'
        }
        finally {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Test-WauConfigDeployerSimplisticLayer is true only when simplistic is stamped' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ('wau-layers-simp-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        try {
            $path = Join-Path $dir 'layers.json'
            Test-WauConfigDeployerSimplisticLayer -Path $path | Should -BeFalse
            Write-WauConfigDeployerLayerStamp -Layer core -PackageVersion '0.1.36' -Path $path
            Test-WauConfigDeployerSimplisticLayer -Path $path | Should -BeFalse
            Write-WauConfigDeployerLayerStamp -Layer simplistic -PackageVersion '0.1.36' -Path $path
            Test-WauConfigDeployerSimplisticLayer -Path $path | Should -BeTrue
        }
        finally {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'reads legacy notifications/uninstall stamp keys as toastMod/uninstallAddon' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ('wau-layers-legacy-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        try {
            $path = Join-Path $dir 'layers.json'
            @{
                core           = '0.1.25'
                uninstall      = '0.1.25'
                notifications  = '0.1.25'
                updatedUtc     = '2026-12-18T00:00:00.0000000Z'
            } | ConvertTo-Json | Set-Content -LiteralPath $path -Encoding UTF8
            $got = Read-WauConfigDeployerLayers -Path $path
            [string]$got.core | Should -Be '0.1.25'
            [string]$got.toastMod | Should -Be '0.1.25'
            [string]$got.uninstallAddon | Should -Be '0.1.25'
        }
        finally {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Composition Deploy scripts' {
    It 'Deploy-CoreAndToastMod includes Simplistic and does not register removal' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-CoreAndToastMod.ps1') -Raw
        $layers = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.Layers.ps1') -Raw
        $text | Should -Match 'Invoke-WauConfigDeployerComposition'
        $layers | Should -Match 'function Invoke-WauConfigDeployerComposition'
        $text | Should -Not -Match 'RegisterRemovalTask'
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $text | Should -Match "-InstallStockWau ToastMod"
        $text | Should -Match "@\('Core', 'ToastMod', 'Simplistic'\)"
        $idxToast = $text.IndexOf("'ToastMod'")
        $idxSimplistic = $text.IndexOf("'Simplistic'")
        $idxSimplistic | Should -BeGreaterThan $idxToast
    }

    It 'Deploy-ToastMod alone stays Toast Mod only (no Simplistic)' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-ToastMod.ps1') -Raw
        $text | Should -Match 'Invoke-WauConfigDeployerComposition'
        $text | Should -Match "@\('ToastMod'\)"
        $text | Should -Not -Match "'Simplistic'"
        $text | Should -Not -Match 'RegisterRemovalTask'
    }

    It 'Deploy-Core does not register removal, install summary mods, or apply Toast Mod MSI switch' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-Core.ps1') -Raw
        $text | Should -Match 'Invoke-WauConfigDeployerComposition'
        $text | Should -Not -Match 'RegisterRemovalTask'
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $text | Should -Not -Match 'Install-WauConfigDeployerSummaryMods'
        $text | Should -Match "-InstallStockWau Stock"
        $text | Should -Not -Match "-InstallStockWau ToastMod"
        $text | Should -Match "@\('Core'\)"
    }

    It 'Deploy-All covers Core, Toast Mod, Simplistic, then Uninstall addon' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-All.ps1') -Raw
        $layers = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.Layers.ps1') -Raw
        $text | Should -Match 'Invoke-WauConfigDeployerComposition'
        $text | Should -Match "-InstallStockWau ToastMod"
        $text | Should -Match "-RegisterRemovalTask"
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $applyList = "@\('Core', 'ToastMod', 'Simplistic', 'UninstallAddon'\)"
        $text | Should -Match $applyList
        $layers | Should -Match "Register-RemovalTask\.ps1"
        $idxCore = $text.IndexOf("'Core'")
        $idxToast = $text.IndexOf("'ToastMod'")
        $idxSimplistic = $text.IndexOf("'Simplistic'")
        $idxUninstall = $text.IndexOf("'UninstallAddon'")
        $idxCore | Should -BeGreaterThan -1
        $idxToast | Should -BeGreaterThan $idxCore
        $idxSimplistic | Should -BeGreaterThan $idxToast
        $idxUninstall | Should -BeGreaterThan $idxSimplistic
    }

    It 'Deploy-UninstallAddon registers the task but does not run Remove-UnwantedApps' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-UninstallAddon.ps1') -Raw
        $text | Should -Match 'Invoke-WauConfigDeployerComposition'
        $text | Should -Match '-RegisterRemovalTask'
        $text | Should -Match "@\('UninstallAddon'\)"
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $text | Should -Not -Match 'InstallStockWau'
    }

    It 'Deploy-ToastMod requires Apply ToastMod only' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-ToastMod.ps1') -Raw
        $text | Should -Match 'Invoke-WauConfigDeployerComposition'
        $text | Should -Match "@\('ToastMod'\)"
        $text | Should -Match '-RequireWauInstalled'
        $text | Should -Not -Match "'Simplistic'"
        $text | Should -Not -Match 'RegisterRemovalTask'
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
    }

    It 'Apply defines Layer ValidateSet Core ToastMod Simplistic UninstallAddon' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Apply-WauConfigDeployer.ps1') -Raw
        $text | Should -Match "ValidateSet\('Core', 'ToastMod', 'Simplistic', 'UninstallAddon'\)"
        $text | Should -Match "\[string\[\]\]\`$Layer = @\('Core'\)"
        $text | Should -Match "\$order = @\('Core', 'ToastMod', 'Simplistic', 'UninstallAddon'\)"
    }

    It 'Install-StockWau is MSI-only and does not chain Apply or Register' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Install-StockWau.ps1') -Raw
        $text | Should -Not -Match 'Apply-WauConfigDeployer'
        $text | Should -Not -Match 'Register-RemovalTask'
        $text | Should -Match '\[switch\]\$ToastMod'
        $text | Should -Match "NOTIFICATIONLEVEL.*=.*'Full'"
    }

    It 'Remove-UnwantedApps does not apply Toast Mod side effects' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Remove-UnwantedApps.ps1') -Raw
        $text | Should -Not -Match 'Install-WauConfigDeployerSummaryMods'
        $text | Should -Not -Match 'Install-WauConfigDeployerToastIcons'
        $text | Should -Not -Match 'Set-WauConfigDeployerNotificationLevelRegistry'
        $text | Should -Match 'Set-WauConfigDeployerLogonRegistry'
        $text | Should -Match 'Set-WauConfigDeployerPatchWeekdays'
    }

    It 'Bootstrap prefers Deploy-All' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Bootstrap-WauConfigDeployer.ps1') -Raw
        $text | Should -Match 'Deploy-All\.ps1'
        $idxDeploy = $text.IndexOf('$deployAll = Join-Path $packageRoot ''Deploy-All.ps1''')
        $idxInstallFallback = $text.IndexOf('elseif (Test-Path -LiteralPath $installScript)')
        $idxDeploy | Should -BeGreaterThan -1
        $idxInstallFallback | Should -BeGreaterThan $idxDeploy
    }

    It 'packageVersion is 0.1.38' {
        $ver = Get-Content -LiteralPath (Join-Path $script:Root 'version.json') -Raw | ConvertFrom-Json
        [string]$ver.packageVersion | Should -Be '0.1.38'
    }

    It 'Deploy-Simplistic exists as a layer-only refresh entrypoint' {
        Test-Path -LiteralPath (Join-Path $script:Root 'Deploy-Simplistic.ps1') | Should -BeTrue
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-Simplistic.ps1') -Raw
        $text | Should -Match 'Invoke-WauConfigDeployerComposition'
        $text | Should -Match "@\('Simplistic'\)"
        $text | Should -Match '-RequireToastModPresent'
        $text | Should -Not -Match 'RegisterRemovalTask'
    }

    It 'old Deploy script names are removed' {
        Test-Path -LiteralPath (Join-Path $script:Root 'Deploy-Notifications.ps1') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Root 'Deploy-Uninstall.ps1') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Root 'Deploy-WauAndNotifications.ps1') | Should -BeFalse
    }
}
