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

Describe 'WAU updates.log encoding and run offset' {
    BeforeAll {
        $script:Utf16Path = Join-Path $script:FixtureDir 'updates-success-utf16le.log'
        $script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("wau-summary-utf16-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:TempRoot -Force | Out-Null
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:TempRoot) {
            Remove-Item -LiteralPath $script:TempRoot -Recurse -Force
        }
    }

    It 'stores the UTF-16 LE fixture with BOM FF FE' {
        $bytes = [System.IO.File]::ReadAllBytes($script:Utf16Path)
        $bytes[0] | Should -Be 0xFF
        $bytes[1] | Should -Be 0xFE
        (Get-WauConfigDeployerUpdatesLogEncoding -Bytes $bytes).CodePage | Should -Be 1200
    }

    It 'parses the UTF-16 LE fixture from offset 0' {
        $run = Get-WauConfigDeployerSummaryRunState -Lines (Read-WauConfigDeployerUpdatesLog -LogPath $script:Utf16Path)
        $run.Finished | Should -BeTrue
        @($run.UpdatingNames) | Should -Be @('7-Zip', 'Google Chrome', 'Xbox Game Bar', 'Visual Studio Code', 'Mozilla Firefox')
        @($run.UpdatedNames) | Should -Be @('7-Zip', 'Google Chrome', 'Xbox Game Bar', 'Visual Studio Code', 'Mozilla Firefox')
    }

    It 'decodes UTF-16 LE after a non-zero seek without the BOM' {
        $runOffset = Get-WauConfigDeployerUpdatesLogRunOffset -LogPath $script:Utf16Path
        $runOffset | Should -BeGreaterThan 0
        $bytes = [System.IO.File]::ReadAllBytes($script:Utf16Path)
        $mid = [int64]($runOffset + 64)
        if (($mid % 2) -eq 1) { $mid++ }
        $lines = @(Read-WauConfigDeployerUpdatesLogFromOffset -LogPath $script:Utf16Path -Offset $mid)
        ($lines -join "`n") | Should -Match 'Updating 7-Zip from'
        ($lines -join "`n") | Should -Not -Match ([char]0)
        $bytes.Length | Should -BeGreaterThan $mid
    }

    It 'detects UTF-16 BE and UTF-8 BOM logs' {
        $utf8 = Join-Path $script:TempRoot 'utf8.log'
        $be = Join-Path $script:TempRoot 'utf16be.log'
        $text = "12:00:01 - Updating 7-Zip from 24.08 to 24.09...`r`n12:00:40 - 7-Zip updated to 24.09!`r`n"
        [System.IO.File]::WriteAllBytes($utf8, [byte[]](0xEF, 0xBB, 0xBF) + [System.Text.Encoding]::UTF8.GetBytes($text))
        [System.IO.File]::WriteAllBytes($be, [byte[]](0xFE, 0xFF) + [System.Text.Encoding]::BigEndianUnicode.GetBytes($text))
        (Get-WauConfigDeployerUpdatesLogEncoding -Bytes ([System.IO.File]::ReadAllBytes($utf8))).WebName | Should -Be 'utf-8'
        (Get-WauConfigDeployerUpdatesLogEncoding -Bytes ([System.IO.File]::ReadAllBytes($be))).CodePage | Should -Be 1201
        $utf8Lines = @(Read-WauConfigDeployerUpdatesLogFromOffset -LogPath $utf8 -Offset 8)
        ($utf8Lines -join "`n") | Should -Match 'Updating 7-Zip from'
        $beOffset = 2 + [System.Text.Encoding]::BigEndianUnicode.GetByteCount("12:00:01 - ")
        $beLines = @(Read-WauConfigDeployerUpdatesLogFromOffset -LogPath $be -Offset $beOffset)
        ($beLines -join "`n") | Should -Match 'Updating 7-Zip from'
    }

    It 'keeps SYSTEM names when the stored offset is after the SYSTEM header and user context follows' {
        $path = Join-Path $script:TempRoot 'usercontext-utf16le.log'
        $prior = @"
#################################################################
#    12/17/2026 - CHECK FOR APP UPDATES (System context - Connected user)
#################################################################
12:00:06 - End of process!
"@
        $current = @"
#################################################################
#    12/17/2026 - CHECK FOR APP UPDATES (System context - Connected user)
#################################################################
12:10:03 - Checking application updates on Winget Repository named 'winget' ..
-> Available update : ShareX. Current version : 22.3.0. Available version : 22.5.0.
-> Available update : 7-Zip. Current version : 24.09. Available version : 26.06.
-> Available update : Notepad++. Current version : 8.8.9. Available version : 8.9.9.1.
12:10:10 - Updating ShareX from 22.3.0 to 22.5.0...
12:10:40 - ShareX updated to 22.5.0!
12:10:41 - Updating 7-Zip from 24.09 to 26.06...
12:11:10 - 7-Zip updated to 26.06!
12:11:11 - Updating Notepad++ from 8.8.9 to 8.9.9.1...
12:11:40 - Notepad++ updated to 8.9.9.1!
12:11:41 - Starting WAU in User context...
#################################################################
#    12/17/2026 - CHECK FOR APP UPDATES (User context)
#################################################################
12:11:50 - Checking application updates on Winget Repository named 'winget' ..
-> Available update : Obsidian. Current version : 1.6.7. Available version : 1.15.1.
12:11:55 - Updating Obsidian from 1.6.7 to 1.15.1...
12:12:20 - Obsidian updated to 1.15.1!
12:12:21 - End of process!
"@
        $full = $prior.TrimEnd() + "`r`n" + $current.TrimEnd() + "`r`n"
        [System.IO.File]::WriteAllBytes($path, [byte[]](0xFF, 0xFE) + [System.Text.Encoding]::Unicode.GetBytes($full))

        $header = '#    12/17/2026 - CHECK FOR APP UPDATES (System context - Connected user)'
        $headerAt = $full.LastIndexOf($header)
        $afterHeaderChars = $headerAt + $header.Length
        $oldPreModOffset = [int64](2 + [System.Text.Encoding]::Unicode.GetByteCount($full.Substring(0, $afterHeaderChars)))
        $aligned = Get-WauConfigDeployerUpdatesLogRunOffset -LogPath $path
        $aligned | Should -BeLessThan $oldPreModOffset

        $tail = @(Read-WauConfigDeployerUpdatesLogFromOffset -LogPath $path -Offset $oldPreModOffset)
        $tailState = Get-WauConfigDeployerSummaryRunState -Lines $tail
        @($tailState.UpdatedNames) | Should -Contain 'Obsidian'
        @($tailState.UpdatedNames) | Should -Not -Contain 'ShareX'

        $fixed = Get-WauConfigDeployerSummaryRunState -Lines (Read-WauConfigDeployerUpdatesLog -LogPath $path)
        $fixed.Finished | Should -BeTrue
        @($fixed.UpdatedNames) | Should -Be @('ShareX', '7-Zip', 'Notepad++', 'Obsidian')
        $start = Get-WauConfigDeployerSummaryToastText -Phase start -UpdatingNames $fixed.UpdatingNames
        $start.Title | Should -Be '4 apps updating'
        $finish = Get-WauConfigDeployerSummaryToastText -Phase finish -UpdatedNames $fixed.UpdatedNames -FailedNames $fixed.FailedNames
        $finish.Title | Should -Be '4 apps updated'
        $finish.Message | Should -Be 'ShareX, 7-Zip, Notepad++, Obsidian'
    }
}

Describe 'Summary toast package wiring' {
    It 'sample config uses SuccessOnly stock WAU notification policy' {
        $cfg = Get-Content -LiteralPath (Join-Path $script:Root 'config/config.json') -Raw | ConvertFrom-Json
        [string]$cfg.notificationLevel | Should -Be 'SuccessOnly'
        [int]$cfg.configVersion | Should -Be 36
        $ver = Get-Content -LiteralPath (Join-Path $script:Root 'version.json') -Raw | ConvertFrom-Json
        [string]$ver.packageVersion | Should -Be '0.1.38'
    }

    It 'Apply Toast Mod writes WAU_NotificationLevel and installs summary mods' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Apply-WauConfigDeployer.ps1') -Raw
        $text | Should -Match 'Set-WauConfigDeployerNotificationLevelRegistry'
        $text | Should -Match 'Install-WauConfigDeployerSummaryMods'
        $text | Should -Match 'Watch-WauSummaryToast\.ps1'
        $text | Should -Match 'WauConfigDeployer\.SummaryToast\.ps1'
        $text | Should -Match "'ToastMod'"
        $deploy = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-ToastMod.ps1') -Raw
        $deploy | Should -Match 'Invoke-WauConfigDeployerComposition'
        $deploy | Should -Match "@\('ToastMod'\)"
    }

    It 'Remove-UnwantedApps keeps removal notify wiring without Toast Mod re-apply' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Remove-UnwantedApps.ps1') -Raw
        $text | Should -Not -Match 'Set-WauConfigDeployerNotificationLevelRegistry'
        $text | Should -Not -Match 'Install-WauConfigDeployerSummaryMods'
        $text | Should -Match 'Removed from your computer|removalNotify|Send-WauConfigDeployerRemovalNotify|Send-WauConfigDeployerRemovalOutcomeNotify|Invoke-WauConfigDeployerRemovalEntry'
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
