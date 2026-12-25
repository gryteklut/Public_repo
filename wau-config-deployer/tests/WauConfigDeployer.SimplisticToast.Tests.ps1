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

    It 'formats in-progress as Software update + names + Updating + N / M apps' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-success.log')
        $start = Get-WauConfigDeployerSimplisticToastText -Phase start -UpdatingNames $run.UpdatingNames
        $start.ShouldSend | Should -BeTrue
        $start.Title | Should -Be 'Software update'
        $start.Progress.Title | Should -Be '7-Zip, Google Chrome, Xbox Game Bar, Visual Studio Code, Mozilla Firefox'
        $start.Progress.Status | Should -Be 'Updating'
        $start.Progress.ValueStringOverride | Should -Be 'Updating 0 / 5 apps'
        $start.Progress.Value | Should -Be '0'
        $start.Message | Should -Be ''
        $mid = Get-WauConfigDeployerSimplisticToastText -Phase progress -UpdatingNames $run.UpdatingNames -CompletedCount 2
        $mid.Progress.ValueStringOverride | Should -Be 'Updating 2 / 5 apps'
        $mid.Progress.Status | Should -Be 'Updating'
        $mid.Progress.Value | Should -Be '0.4'
    }

    It 'formats finish as Updated X apps with successes only' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-success.log')
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.Title | Should -Be 'Software update'
        $finish.Progress.ValueStringOverride | Should -Be 'Updated 5 apps'
        $finish.Progress.Status | Should -Be 'Updated'
        $finish.Progress.Value | Should -Be '1'
        $finish.Progress.Title | Should -Be '7-Zip, Google Chrome, Xbox Game Bar, Visual Studio Code, Mozilla Firefox'
        $finish.Message | Should -Be ''
    }

    It 'omits failures from finish copy' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-partial.log')
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames $run.UpdatedNames -FailedNames $run.FailedNames
        $finish.ShouldSend | Should -BeTrue
        $finish.Progress.ValueStringOverride | Should -Be 'Updated 4 apps'
        $finish.Progress.Title | Should -Be '7-Zip, Google Chrome, Xbox Game Bar, Visual Studio Code'
        $finish.Progress.Title | Should -Not -Match 'Firefox'
        $finish.Message | Should -Not -Match 'Failed'
        $finish.Message | Should -Not -Match 'Firefox'
    }

    It 'skips finish toast when every app failed' {
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames @() -FailedNames @('Mozilla Firefox')
        $finish.ShouldSend | Should -BeFalse
    }

    It 'optional version lines go in Message only when enabled' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Get-FixtureLines 'updates-success.log')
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
            $text.Title | Should -Be 'Software update'
            $text.Progress.Title | Should -Be '7-Zip, WinRAR'
            $text.Progress.Status | Should -Be 'Updating'
            $text.Progress.ValueStringOverride | Should -Be 'Updating 0 / 2 apps'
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
        $layers = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.Layers.ps1') -Raw
        $text | Should -Match "@\('Simplistic'\)"
        $text | Should -Match '-RequireToastModPresent'
        $layers | Should -Match 'Toast Mod is not applied'
        $text | Should -Not -Match 'RegisterRemovalTask'
        $text | Should -Not -Match "scripts\\Remove-UnwantedApps\.ps1"
        $text | Should -Not -Match 'InstallStockWau'
    }

    It 'Deploy-All includes Simplistic after Toast Mod and before Uninstall addon' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-All.ps1') -Raw
        $text | Should -Match 'Invoke-WauConfigDeployerComposition'
        $text | Should -Match "@\('Core', 'ToastMod', 'Simplistic', 'UninstallAddon'\)"
        $idxToast = $text.IndexOf("'ToastMod'")
        $idxSimplistic = $text.IndexOf("'Simplistic'")
        $idxUninstall = $text.IndexOf("'UninstallAddon'")
        $idxSimplistic | Should -BeGreaterThan $idxToast
        $idxUninstall | Should -BeGreaterThan $idxSimplistic
    }

    It 'Deploy-CoreAndToastMod includes Simplistic after Toast Mod; Deploy-ToastMod does not' {
        $coreToast = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-CoreAndToastMod.ps1') -Raw
        $coreToast | Should -Match 'Invoke-WauConfigDeployerComposition'
        $coreToast | Should -Match "@\('Core', 'ToastMod', 'Simplistic'\)"
        $idxToast = $coreToast.IndexOf("'ToastMod'")
        $idxSimplistic = $coreToast.IndexOf("'Simplistic'")
        $idxSimplistic | Should -BeGreaterThan $idxToast
        $toastOnly = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-ToastMod.ps1') -Raw
        $toastOnly | Should -Match 'Invoke-WauConfigDeployerComposition'
        $toastOnly | Should -Match "@\('ToastMod'\)"
        $toastOnly | Should -Not -Match "'Simplistic'"
    }

    It 'Apply ValidateSet and order include Simplistic after ToastMod' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Apply-WauConfigDeployer.ps1') -Raw
        $text | Should -Match "ValidateSet\('Core', 'ToastMod', 'Simplistic', 'UninstallAddon'\)"
        $text | Should -Match "\$order = @\('Core', 'ToastMod', 'Simplistic', 'UninstallAddon'\)"
        $text | Should -Match "Write-WauConfigDeployerPresentation"
    }

    It 'watcher dispatches progress + NoIcon for Simplistic' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Watch-WauSummaryToast.ps1') -Raw
        $text | Should -Match 'Get-WauConfigDeployerPresentedToastText'
        $text | Should -Match 'Send-WauConfigDeployerWatcherToast'
        $text | Should -Match 'Get-WauConfigDeployerNonEmptyToastMessage'
        $text | Should -Match 'CompletedCount'
        $text | Should -Not -Match 'Message\s*=\s*\$text\.Message'
    }

    It 'never binds empty Message into toast helpers' {
        Get-WauConfigDeployerNonEmptyToastMessage -Message '' | Should -Not -BeNullOrEmpty
        Get-WauConfigDeployerNonEmptyToastMessage -Message '' | Should -Not -Be ''
        Get-WauConfigDeployerNonEmptyToastMessage -Message 'Notepad++' | Should -Be 'Notepad++'
        $sum = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.SummaryToast.ps1') -Raw
        $sum | Should -Match 'Get-WauConfigDeployerNonEmptyToastMessage'
        $sum | Should -Match 'AllowEmptyString'
        $notify = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.Notify.ps1') -Raw
        $notify | Should -Match 'AllowEmptyString'
        # Simulate Devbox crash path: empty Simplistic Message must not throw on SummaryToast binding.
        $caught = $null
        try {
            $null = Send-WauConfigDeployerSummaryToast -Title 'Software update' -Message '' -MessageType 'info' -NoIcon -Progress @{
                Title               = 'Notepad++, WinRAR'
                Status              = 'Updating'
                Value               = '0'
                ValueStringOverride = 'Updating 0 / 2 apps'
            }
        }
        catch {
            $caught = $_.Exception.Message
        }
        $caught | Should -BeNullOrEmpty
    }

    It 'Notify supports NoIcon and static progress XML' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.Notify.ps1') -Raw
        $text | Should -Match '\[switch\]\$NoIcon'
        $text | Should -Match '\[hashtable\]\$Progress'
        $text | Should -Match '<progress'
        $text | Should -Match 'valueStringOverride'
    }

    It 'Simplistic Apply and pre-mod mute stock per-app toasts (None)' {
        $apply = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Apply-WauConfigDeployer.ps1') -Raw
        $apply | Should -Match "Set-WauConfigDeployerNotificationLevelRegistry -Level 'None'"
        $apply | Should -Match 'Install-WauConfigDeployerSummaryMods'
        $mod = Get-Content -LiteralPath (Join-Path $script:Root 'mods/_WAU-mods.ps1') -Raw
        $mod | Should -Match "notifyLevel = 'None'"
        $mod | Should -Match 'simplisticOn'
        $mod | Should -Match 'presentation\.json'
    }

    It 'packageVersion is 0.1.38 and sample configVersion is 36' {
        $ver = Get-Content -LiteralPath (Join-Path $script:Root 'version.json') -Raw | ConvertFrom-Json
        [string]$ver.packageVersion | Should -Be '0.1.38'
        $cfg = Get-Content -LiteralPath (Join-Path $script:Root 'config/config.json') -Raw | ConvertFrom-Json
        [int]$cfg.configVersion | Should -Be 36
        [bool]$cfg.simplisticShowVersions | Should -BeFalse
    }

    It 'formats removal success and fail as Software update + progress + NoIcon copy' {
        $ok = Get-WauConfigDeployerSimplisticRemovalToastText -AppName 'Notepad++' -Removed:$true
        $ok.ShouldSend | Should -BeTrue
        $ok.Title | Should -Be 'Software update'
        $ok.Message | Should -Be ''
        $ok.Progress.Title | Should -Be 'Notepad++'
        $ok.Progress.Status | Should -Be 'Removed'
        $ok.Progress.Value | Should -Be '1'
        $ok.Progress.ValueStringOverride | Should -Be 'Removed from your computer'
        $fail = Get-WauConfigDeployerSimplisticRemovalToastText -AppName 'WinRAR' -Removed:$false
        $fail.Progress.Status | Should -Be 'Failed'
        $fail.Progress.Value | Should -Be '0'
        $fail.Progress.ValueStringOverride | Should -Be 'Could not be removed from your computer'
        foreach ($s in @($ok.Title, $ok.Progress.Status, $ok.Progress.ValueStringOverride, $fail.Progress.Status, $fail.Progress.ValueStringOverride)) {
            $s | Should -Match '^[ -~]+$'
        }
    }

    It 'removal notify path uses Simplistic outcome helper and always NoIcon' {
        $notify = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.Notify.ps1') -Raw
        $notify | Should -Match 'Send-WauConfigDeployerRemovalOutcomeNotify'
        $notify | Should -Match 'Test-WauConfigDeployerSimplisticLayer'
        $notify | Should -Match 'Get-WauConfigDeployerSimplisticRemovalToastText'
        $notify | Should -Match 'NoIcon\s*=\s*\$true'
        $notify | Should -Match 'text-only'
        $silent = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.SilentUninstall.ps1') -Raw
        $silent | Should -Match 'Send-WauConfigDeployerRemovalOutcomeNotify'
        $silent | Should -Match 'Send-WauConfigDeployerRemovalNotify[^\r\n]*-NoIcon'
        $remove = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Remove-UnwantedApps.ps1') -Raw
        $remove | Should -Match 'WauConfigDeployer\.Layers\.ps1'
        $remove | Should -Match 'WauConfigDeployer\.SimplisticToast\.ps1'
        $layers = Get-Content -LiteralPath (Join-Path $script:Root 'Shared/WauConfigDeployer.Layers.ps1') -Raw
        $layers | Should -Match 'function Test-WauConfigDeployerSimplisticLayer'
    }

    It 'Simplistic strings stay ASCII-only' {
        $start = Get-WauConfigDeployerSimplisticToastText -Phase start -UpdatingNames @('7-Zip')
        $finish = Get-WauConfigDeployerSimplisticToastText -Phase finish -UpdatedNames @('7-Zip') -FailedNames @('WinRAR')
        foreach ($s in @($start.Title, $start.Progress.Status, $start.Progress.ValueStringOverride, $finish.Progress.ValueStringOverride)) {
            $s | Should -Match '^[ -~]+$'
            $s | Should -Not -Match [char]0x00B7
        }
    }
}
