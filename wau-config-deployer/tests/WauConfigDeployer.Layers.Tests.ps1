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
            Write-WauConfigDeployerLayerStamp -Layer core -PackageVersion '0.1.25' -Path $path
            Write-WauConfigDeployerLayerStamp -Layer notifications -PackageVersion '0.1.25' -Path $path
            $got = Read-WauConfigDeployerLayers -Path $path
            [string]$got.core | Should -Be '0.1.25'
            $got.uninstall | Should -BeNullOrEmpty
            [string]$got.notifications | Should -Be '0.1.25'
            [string]$got.updatedUtc | Should -Match '^\d{4}-'
        }
        finally {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Composition Deploy scripts' {
    It 'Deploy-WauAndNotifications does not register or run removal' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-WauAndNotifications.ps1') -Raw
        $text | Should -Not -Match 'Register-RemovalTask\.ps1'
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $text | Should -Not -Match "Join-Path .*Remove-UnwantedApps"
        $text | Should -Match 'MuteNotifications'
        $text | Should -Match "-Layer', 'Core'"
        $text | Should -Match "-Layer', 'Notifications'"
    }

    It 'Deploy-Core does not register removal, install summary mods, or mute notifications' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-Core.ps1') -Raw
        $text | Should -Not -Match 'Register-RemovalTask\.ps1'
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $text | Should -Not -Match 'Install-WauConfigDeployerSummaryMods'
        $text | Should -Not -Match 'MuteNotifications'
        $text | Should -Match "-Layer', 'Core'"
    }

    It 'Deploy-All covers core, uninstall registration, and notifications' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-All.ps1') -Raw
        $text | Should -Match "-Layer', 'Core'"
        $text | Should -Match "-Layer', 'Uninstall'"
        $text | Should -Match 'Register-RemovalTask\.ps1'
        $text | Should -Match "-Layer', 'Notifications'"
        $text | Should -Match 'MuteNotifications'
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $text | Should -Not -Match "Join-Path .*Remove-UnwantedApps"
    }

    It 'Deploy-Uninstall registers the task but does not run Remove-UnwantedApps' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-Uninstall.ps1') -Raw
        $text | Should -Match 'Register-RemovalTask\.ps1'
        $text | Should -Match "-Layer', 'Uninstall'"
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $text | Should -Not -Match "Join-Path .*Remove-UnwantedApps"
        $text | Should -Not -Match 'Install-StockWau'
    }

    It 'Deploy-Notifications requires Apply Notifications only' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-Notifications.ps1') -Raw
        $text | Should -Match "-Layer', 'Notifications'"
        $text | Should -Not -Match 'Register-RemovalTask\.ps1'
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $text | Should -Not -Match "Join-Path .*Remove-UnwantedApps"
    }

    It 'Apply defines Layer ValidateSet Core Uninstall Notifications' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Apply-WauConfigDeployer.ps1') -Raw
        $text | Should -Match "ValidateSet\('Core', 'Uninstall', 'Notifications'\)"
        $text | Should -Match "\[string\[\]\]\`$Layer = @\('Core'\)"
    }

    It 'Install-StockWau is MSI-only and does not chain Apply or Register' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Install-StockWau.ps1') -Raw
        $text | Should -Not -Match 'Apply-WauConfigDeployer'
        $text | Should -Not -Match 'Register-RemovalTask'
        $text | Should -Match 'MuteNotifications'
        $text | Should -Match "NOTIFICATIONLEVEL.*=.*'Full'"
    }

    It 'Remove-UnwantedApps does not apply notifications layer side effects' {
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

    It 'packageVersion is 0.1.25' {
        $ver = Get-Content -LiteralPath (Join-Path $script:Root 'version.json') -Raw | ConvertFrom-Json
        [string]$ver.packageVersion | Should -Be '0.1.25'
    }
}
