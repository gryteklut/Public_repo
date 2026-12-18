#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    $paths = Join-Path $root 'Shared/WauConfigDeployer.Paths.ps1'
    $config = Join-Path $root 'Shared/WauConfigDeployer.Config.ps1'
    $tasks = Join-Path $root 'Shared/WauConfigDeployer.WauTasks.ps1'
    . $paths
    . $config
    . $tasks
    $script:RemoveSource = Get-Content -LiteralPath (Join-Path $root 'scripts/Remove-UnwantedApps.ps1') -Raw
}

Describe 'WAU schedule resync (item 16)' {
    It 'defines logon registry and weekday helpers in Shared' {
        (Get-Command Set-WauConfigDeployerLogonRegistry -ErrorAction Stop).Name | Should -Be 'Set-WauConfigDeployerLogonRegistry'
        $tasksSource = Get-Content -LiteralPath (Join-Path $root 'Shared/WauConfigDeployer.WauTasks.ps1') -Raw
        $tasksSource | Should -Match 'function Set-WauConfigDeployerLogonRegistry'
        $tasksSource | Should -Match 'function Set-WauConfigDeployerPatchWeekdays'
        $tasksSource | Should -Match 'New-ScheduledTaskTrigger -AtLogOn'
        $tasksSource | Should -Match 'StartWhenAvailable'
    }

    It 'Remove-UnwantedApps.ps1 calls schedule resync after excluded_apps refresh' {
        $script:RemoveSource | Should -Match 'Refreshed excluded_apps\.txt'
        $script:RemoveSource | Should -Match 'Set-WauConfigDeployerLogonRegistry'
        $script:RemoveSource | Should -Match 'Set-WauConfigDeployerPatchWeekdays'
        $script:RemoveSource | Should -Not -Match 'Set-WauConfigDeployerNotificationLevelRegistry'
        $script:RemoveSource | Should -Not -Match 'Install-WauConfigDeployerSummaryMods'
        $idxExcluded = $script:RemoveSource.IndexOf('Refreshed excluded_apps.txt')
        $idxLogon = $script:RemoveSource.IndexOf('Set-WauConfigDeployerLogonRegistry')
        $idxWeek = $script:RemoveSource.IndexOf('Set-WauConfigDeployerPatchWeekdays')
        $idxExcluded | Should -BeGreaterThan -1
        $idxLogon | Should -BeGreaterThan $idxExcluded
        $idxWeek | Should -BeGreaterThan $idxLogon
    }

    It 'Apply-WauConfigDeployer.ps1 copies WauTasks into ProgramData Shared' {
        $apply = Get-Content -LiteralPath (Join-Path $root 'scripts/Apply-WauConfigDeployer.ps1') -Raw
        $apply | Should -Match 'WauConfigDeployer\.WauTasks\.ps1'
    }
}