#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WauConfigDeployer.Paths.ps1')
    . (Join-Path $root 'Shared/WauConfigDeployer.SummaryToast.ps1')
    . (Join-Path $root 'Shared/WauConfigDeployer.SimplisticToast.ps1')
    $script:Root = $root
    $script:FixtureDir = Join-Path $PSScriptRoot 'fixtures'

    function Get-FixtureLines([string]$Name) {
        return @(Get-Content -LiteralPath (Join-Path $script:FixtureDir $Name))
    }
}

Describe 'Simplistic toast presentation' {
    It 'keeps classic Toast Mod copy unchanged' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-success.log')
        $start = Get-WauConfigDeployerSummaryToastText -Phase start -UpdatingNames $run.UpdatingNames
        $start.Title | Should -Be '5 apps updating'
        $start.Message | Should -Be '7-Zip, Google Chrome, Xbox Game Bar, Visual Studio Code, Mozilla Firefox'
        $finish = Get-WauConfigDeployerSummaryToastText -Phase finish -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.Title | Should -Be '5 apps updated'
    }

    It 'formats Simplistic start/finish with progress override and newline names' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-success.log')
        $start = Get-WauConfigDeployerSimplisticToastText -Phase start -UpdatingNames $run.UpdatingNames
        $start.ShouldSend | Should -BeTrue
        $start.Title | Should -Be 'Application updates'
        $start.Progress.ValueStringOverride | Should -Be 'Updating 0 / 5 apps'
        $start.Progress.Status | Should -Be 'Updating...'
        $start.Progress.Value | Should -Be '0'
        $start.Message | Should -Be (@('7-Zip', 'Google Chrome', 'Xbox Game Bar', 'Visual Studio Code', 'Mozilla Firefox') -join [Environment]::NewLine)
        $mid = Get-WauConfigDeployerSimplisticToastText -Phase progress -UpdatingNames $run.UpdatingNames -CompletedCount 2
        $mid.Progress.ValueStringOverride | Should -Be 'Updating 2 / 5 apps'
        $mid.Progress.Value | Should -Be '0.4'
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.Title | Should -Be 'Application updates'
        $finish.Progress.ValueStringOverride | Should -Be 'Updated 5 / 5 apps'
        $finish.Progress.Status | Should -Be 'Done'
        $finish.Progress.Value | Should -Be '1'
        $finish.Message | Should -Be (@('7-Zip', 'Google Chrome', 'Xbox Game Bar', 'Visual Studio Code', 'Mozilla Firefox') -join [Environment]::NewLine)
    }

    It 'formats single-app progress overrides' {
        $start = Get-WauConfigDeployerSimplisticToastText -Phase start -UpdatingNames @('WinRAR')
        $start.Progress.ValueStringOverride | Should -Be 'Updating 0 / 1 apps'
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames @('WinRAR')
        $finish.Progress.ValueStringOverride | Should -Be 'Updated 1 / 1 apps'
    }

    It 'formats Simplistic partial failure progress' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-partial.log')
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.Progress.ValueStringOverride | Should -Be 'Updated 4 / 5 apps'
        $finish.Progress.Status | Should -Be 'Completed with errors'
        $finish.Message | Should -Match 'Failed:'
        $finish.Message | Should -Match 'Mozilla Firefox'
    }

    It 'exposes version details from updates.log and optional version body lines' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-success.log')
        @($run.UpdatingDetails).Count | Should -Be 5
        $first = @($run.UpdatingDetails)[0]
        [string]$first.Name | Should -Be '7-Zip'
        [string]$first.From | Should -Be '24.08'
        [string]$first.To | Should -Be '24.09'
        $zip = @($run.UpdatedDetails) | Where-Object { $_.Name -eq '7-Zip' } | Select-Object -First 1
        [string]$zip.To | Should -Be '24.09'

        $start = Get-WauConfigDeployerSimplisticToastText -Phase start -UpdatingNames $run.UpdatingNames -UpdatingDetails $run.UpdatingDetails -ShowVersions:$true
        $start.Message | Should -Match 'Updating 7-Zip from 24.08 to 24.09'
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames $run.UpdatedNames -UpdatedDetails $run.UpdatedDetails -ShowVersions:$true
        $finish.Message | Should -Match 'Updated 7-Zip to 24.09'
    }

    It 'dispatcher uses Simplistic when presentation.json style is simplistic' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ('wau-pres-' + [guid]::NewGuid().ToString('N'))
        $prevProgramData = $env:ProgramData
        New-Item -ItemType Directory -Path (Join-Path $dir 'WauConfigDeployer') -Force | Out-Null
        try {
            $env:ProgramData = $dir
            Write-WauConfigDeployerPresentation -Style simplistic -ShowVersions:$false
            $text = Get-WauConfigDeployerPresentedToastText -Phase start -UpdatingNames @('7-Zip', 'WinRAR')
            $text.Title | Should -Be 'Application updates'
            $text.Progress.ValueStringOverride | Should -Be 'Updating 0 / 2 apps'
            $text.Message | Should -Be (@('7-Zip', 'WinRAR') -join [Environment]::NewLine)
        }
        finally {
            if ($null -eq $prevProgramData) { Remove-Item Env:\ProgramData -ErrorAction SilentlyContinue }
            else { $env:ProgramData = $prevProgramData }
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Simplistic package wiring' {
    It 'Deploy-Simplistic applies Simplistic only and skips removal' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-Simplistic.ps1') -Raw
        $text | Should -Match "-Layer', 'Simplistic'"
        $text | Should -Match 'Toast Mod is not applied'
        $text | Should -Not -Match 'Register-RemovalTask\.ps1'
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $text | Should -Not -Match 'Install-StockWau'
    }

    It 'Deploy-All does not include Simplistic' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-All.ps1') -Raw
        $text | Should -Not -Match 'Simplistic'
        $text | Should -Not -Match 'Deploy-Simplistic'
    }

    It 'Apply ValidateSet and order include Simplistic after ToastMod' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Apply-WauConfigDeployer.ps1') -Raw
        $text | Should -Match "ValidateSet\('Core', 'ToastMod', 'Simplistic', 'UninstallAddon'\)"
        $text | Should -Match "\$order = @\('Core', 'ToastMod', 'Simplistic', 'UninstallAddon'\)"
        $text | Should -Match "Write-WauConfigDeployerPresentation"
        $idxToast = $text.IndexOf("'ToastMod'")
        $idxSimple = $text.IndexOf("'Simplistic'")
        $idxToast | Should -BeGreaterThan -1
        $idxSimple | Should -BeGreaterThan $idxToast
    }

    It 'watcher dispatches progress + NoIcon for Simplistic' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Watch-WauSummaryToast.ps1') -Raw
        $text | Should -Match 'Get-WauConfigDeployerPresentedToastText'
        $text | Should -Match 'WauConfigDeployer\.SimplisticToast\.ps1'
        $text | Should -Not -Match 'Get-WauConfigDeployerSummaryToastText -Phase'
        $text | Should -Match "presentationStyle -eq 'simplistic'"
        $text | Should -Match "sendArgs\['NoIcon'\]"
        $text | Should -Match "sendArgs\['Progress'\]"
        $text | Should -Match 'CompletedCount'
    }

    It 'Notify supports NoIcon and static progress XML' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.Notify.ps1') -Raw
        $text | Should -Match '\[switch\]\$NoIcon'
        $text | Should -Match 'if \(-not \$NoIcon\)'
        $text | Should -Match 'appLogoOverride'
        $text | Should -Match '\[hashtable\]\$Progress'
        $text | Should -Match '<progress'
        $text | Should -Match 'valueStringOverride'
        $text | Should -Match 'UpdateAsync'
    }

    It 'packageVersion is 0.1.30 and sample configVersion is 30' {
        $ver = Get-Content -LiteralPath (Join-Path $script:Root 'version.json') -Raw | ConvertFrom-Json
        [string]$ver.packageVersion | Should -Be '0.1.30'
        $cfg = Get-Content -LiteralPath (Join-Path $script:Root 'config/config.json') -Raw | ConvertFrom-Json
        [int]$cfg.configVersion | Should -Be 30
        [bool]$cfg.simplisticShowVersions | Should -BeFalse
    }

    It 'Simplistic progress strings stay ASCII-only' {
        $start = Get-WauConfigDeployerSimplisticToastText -Phase start -UpdatingNames @('7-Zip')
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames @('7-Zip') -FailedNames @('WinRAR')
        foreach ($s in @($start.Title, $start.Progress.ValueStringOverride, $finish.Title, $finish.Progress.ValueStringOverride, $finish.Progress.Status)) {
            $s | Should -Match '^[ -~]+$'
            $s | Should -Not -Match [char]0x00B7
            $s | Should -Not -Match 'Â'
        }
    }
}
