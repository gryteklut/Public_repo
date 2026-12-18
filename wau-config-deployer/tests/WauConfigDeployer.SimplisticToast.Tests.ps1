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

    It 'formats Simplistic start and finish with Application noun and newline names' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-success.log')
        $start = Get-WauConfigDeployerSimplisticToastText -Phase start -UpdatingNames $run.UpdatingNames
        $start.ShouldSend | Should -BeTrue
        $start.Title | Should -Be 'Updating - 5 Applications'
        $start.Message | Should -Be (@('7-Zip', 'Google Chrome', 'Xbox Game Bar', 'Visual Studio Code', 'Mozilla Firefox') -join [Environment]::NewLine)
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.Title | Should -Be 'Updated - 5 Applications'
        $finish.Message | Should -Be (@('7-Zip', 'Google Chrome', 'Xbox Game Bar', 'Visual Studio Code', 'Mozilla Firefox') -join [Environment]::NewLine)
    }

    It 'uses singular Application for one app' {
        $start = Get-WauConfigDeployerSimplisticToastText -Phase start -UpdatingNames @('WinRAR')
        $start.Title | Should -Be 'Updating - 1 Application'
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames @('WinRAR')
        $finish.Title | Should -Be 'Updated - 1 Application'
    }

    It 'formats Simplistic partial failure titles' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-partial.log')
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.Title | Should -Be 'Updated - 4 of 5 Applications'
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
            $text.Title | Should -Be 'Updating - 2 Applications'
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

    It 'watcher dispatches presented toast text and loads Simplistic Shared when present' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Watch-WauSummaryToast.ps1') -Raw
        $text | Should -Match 'Get-WauConfigDeployerPresentedToastText'
        $text | Should -Match 'WauConfigDeployer\.SimplisticToast\.ps1'
        $text | Should -Not -Match 'Get-WauConfigDeployerSummaryToastText -Phase'
        $text | Should -Match "presentationStyle -eq 'simplistic'"
        $text | Should -Match "sendArgs\['NoIcon'\]"
    }

    It 'Notify NoIcon omits appLogoOverride status glyphs' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.Notify.ps1') -Raw
        $text | Should -Match '\[switch\]\$NoIcon'
        $text | Should -Match 'if \(-not \$NoIcon\)'
        $text | Should -Match 'appLogoOverride'
    }

    It 'packageVersion is 0.1.29 and sample configVersion is 29' {
        $ver = Get-Content -LiteralPath (Join-Path $script:Root 'version.json') -Raw | ConvertFrom-Json
        [string]$ver.packageVersion | Should -Be '0.1.29'
        $cfg = Get-Content -LiteralPath (Join-Path $script:Root 'config/config.json') -Raw | ConvertFrom-Json
        [int]$cfg.configVersion | Should -Be 29
        [bool]$cfg.simplisticShowVersions | Should -BeFalse
    }

    It 'Simplistic titles stay ASCII-only (no UTF-8 middle-dot mojibake)' {
        $start = Get-WauConfigDeployerSimplisticToastText -Phase start -UpdatingNames @('7-Zip')
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames @('7-Zip') -FailedNames @('WinRAR')
        foreach ($title in @($start.Title, $finish.Title)) {
            $title | Should -Match '^[ -~]+$'
            $title | Should -Not -Match [char]0x00B7
            $title | Should -Not -Match 'Â'
        }
    }
}
