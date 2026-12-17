#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WauConfigDeployer.Paths.ps1')
    . (Join-Path $root 'Shared/WauConfigDeployer.SummaryToast.ps1')
    $script:Root = $root
    $script:FixtureDir = Join-Path $PSScriptRoot 'fixtures'

    function Get-FixtureLines([string]$Name) {
        return @(Get-Content -LiteralPath (Join-Path $script:FixtureDir $Name))
    }
}

Describe 'WAU updates.log summary parse' {
    It 'parses a five-app success run' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-success.log')
        $run.Finished | Should -BeTrue
        @($run.UpdatingNames) | Should -Be @('7-Zip', 'Google Chrome', 'Xbox Game Bar', 'Visual Studio Code', 'Mozilla Firefox')
        @($run.UpdatedNames) | Should -Be @('7-Zip', 'Google Chrome', 'Xbox Game Bar', 'Visual Studio Code', 'Mozilla Firefox')
        @($run.FailedNames).Count | Should -Be 0
        $start = Get-WauConfigDeployerSummaryToastText -Phase start -UpdatingNames $run.UpdatingNames
        $start.ShouldSend | Should -BeTrue
        $start.Title | Should -Be '5 apps updating'
        $start.Message | Should -Be '7-Zip, Google Chrome, Xbox Game Bar, Visual Studio Code, Mozilla Firefox'
        $finish = Get-WauConfigDeployerSummaryToastText -Phase finish -UpdatingNames $run.UpdatingNames -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.Title | Should -Be '5 apps updated'
        $finish.Message | Should -Be '7-Zip, Google Chrome, Xbox Game Bar, Visual Studio Code, Mozilla Firefox'
    }

    It 'parses a partial failure run' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-partial.log')
        $run.Finished | Should -BeTrue
        @($run.UpdatedNames) | Should -Be @('7-Zip', 'Google Chrome', 'Xbox Game Bar', 'Visual Studio Code')
        @($run.FailedNames) | Should -Be @('Mozilla Firefox')
        $finish = Get-WauConfigDeployerSummaryToastText -Phase finish -UpdatingNames $run.UpdatingNames -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.Title | Should -Be '4 of 5 apps updated'
        $finish.Message | Should -Be 'Updated: 7-Zip, Google Chrome, Xbox Game Bar, Visual Studio Code. Failed: Mozilla Firefox'
    }

    It 'treats a no-update run as finished with no toast' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-none.log')
        $run.Finished | Should -BeTrue
        @($run.UpdatingNames).Count | Should -Be 0
        $start = Get-WauConfigDeployerSummaryToastText -Phase start -UpdatingNames $run.UpdatingNames
        $start.ShouldSend | Should -BeFalse
        $finish = Get-WauConfigDeployerSummaryToastText -Phase finish -UpdatingNames $run.UpdatingNames -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.ShouldSend | Should -BeFalse
    }

    It 'does not finish while user context is still pending' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-usercontext.log')
        $run.UserContextPending | Should -BeTrue
        $run.Finished | Should -BeFalse
        @($run.UpdatedNames) | Should -Contain '7-Zip'
    }

    It 'finishes after the user-context pass and keeps SYSTEM outcomes' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-usercontext-done.log')
        $run.UserContextPending | Should -BeFalse
        $run.Finished | Should -BeTrue
        @($run.UpdatedNames) | Should -Be @('7-Zip', 'Visual Studio Code')
        $finish = Get-WauConfigDeployerSummaryToastText -Phase finish -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.Title | Should -Be '2 apps updated'
    }

    It 'uses singular titles for one app' {
        $start = Get-WauConfigDeployerSummaryToastText -Phase start -UpdatingNames @('7-Zip')
        $start.Title | Should -Be '1 app updating'
        $finish = Get-WauConfigDeployerSummaryToastText -Phase finish -UpdatedNames @('7-Zip')
        $finish.Title | Should -Be '1 app updated'
    }

    It 'truncates a long toast body' {
        $names = 1..40 | ForEach-Object { "Very Long Application Name $_" }
        $start = Get-WauConfigDeployerSummaryToastText -Phase start -UpdatingNames $names
        $start.Message.Length | Should -BeLessOrEqual 220
        $start.Message | Should -Match '\.\.\.$'
    }
}

Describe 'Summary toast package wiring' {
    It 'sample config mutes stock WAU notifications' {
        $cfg = Get-Content -LiteralPath (Join-Path $script:Root 'config/config.json') -Raw | ConvertFrom-Json
        [string]$cfg.notificationLevel | Should -Be 'None'
        [int]$cfg.configVersion | Should -Be 25
        $ver = Get-Content -LiteralPath (Join-Path $script:Root 'version.json') -Raw | ConvertFrom-Json
        [string]$ver.packageVersion | Should -Be '0.1.22'
    }

    It 'Apply writes WAU_NotificationLevel and installs summary mods' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Apply-WauConfigDeployer.ps1') -Raw
        $text | Should -Match 'Set-WauConfigDeployerNotificationLevelRegistry'
        $text | Should -Match 'Install-WauConfigDeployerSummaryMods'
        $text | Should -Match 'Watch-WauSummaryToast\.ps1'
        $text | Should -Match 'WauConfigDeployer\.SummaryToast\.ps1'
    }

    It 'Remove-UnwantedApps re-syncs mute and summary mods' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Remove-UnwantedApps.ps1') -Raw
        $text | Should -Match 'Set-WauConfigDeployerNotificationLevelRegistry'
        $text | Should -Match 'Install-WauConfigDeployerSummaryMods'
        $text | Should -Match 'Removed from your computer|removalNotify|Send-WauConfigDeployerRemovalNotify|Invoke-WauConfigDeployerRemovalEntry'
    }

    It 'pre-mod continues WAU and does not abort' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'mods/_WAU-mods.ps1') -Raw
        $text | Should -Match 'Action\s+=\s+''Continue'''
        $text | Should -Match 'Watch-WauSummaryToast\.ps1'
        $text | Should -Not -Match '(?im)^\s*exit\s+1\s*$'
        $text | Should -Not -Match '"Abort"'
        Test-Path -LiteralPath (Join-Path $script:Root 'mods/_WAU-mods-postsys.ps1') | Should -BeTrue
    }
}
