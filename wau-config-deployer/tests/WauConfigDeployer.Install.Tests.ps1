#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
}

Describe 'Install-StockWau.ps1 WAU MSI and 64-bit host' {
    It 'relaunches via Sysnative when the process is 32-bit on a 64-bit OS' {
        $path = Join-Path $script:Root 'scripts/Install-StockWau.ps1'
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match 'Sysnative\\WindowsPowerShell\\v1\.0\\powershell\.exe'
        $text | Should -Match 'Is64BitOperatingSystem'
        $text | Should -Match '-not \[Environment\]::Is64BitProcess'
    }

    It 'skips MSI when installed WAU is at or above the package pin' {
        $path = Join-Path $script:Root 'scripts/Install-StockWau.ps1'
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match 'Get-WauConfigDeployerInstalledWauVersion'
        $text | Should -Match 'Test-WauConfigDeployerWauVersionAtLeast'
        $text | Should -Match 'skipping MSI'
    }

    It 'treats msiexec exit 1638 as success' {
        $path = Join-Path $script:Root 'scripts/Install-StockWau.ps1'
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match '1638'
        $text | Should -Match '0, 3010'
    }
}

Describe 'Bootstrap-WauConfigDeployer.ps1 64-bit host' {
    It 'relaunches via Sysnative when the process is 32-bit on a 64-bit OS' {
        $path = Join-Path $script:Root 'scripts/Bootstrap-WauConfigDeployer.ps1'
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match 'Sysnative\\WindowsPowerShell\\v1\.0\\powershell\.exe'
        $text | Should -Match '-PackageZipUrl'
        $text | Should -Match '-SkipHashCheck'
    }

    It 'omits empty ExpectedSha256 from Sysnative Start-Process ArgumentList' {
        $path = Join-Path $script:Root 'scripts/Bootstrap-WauConfigDeployer.ps1'
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match 'if \(-not \[string\]::IsNullOrWhiteSpace\(\$ExpectedSha256\)\)'
        $text | Should -Match '\$argList \+= @\(''-ExpectedSha256'', \$ExpectedSha256\)'
        $text | Should -Match 'Sysnative relaunch ArgumentList contained an empty element'
    }

    It 'passes SkipHashCheck to Sysnative child as switch syntax, not True/False strings' {
        $path = Join-Path $script:Root 'scripts/Bootstrap-WauConfigDeployer.ps1'
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match 'if \(-not \$SkipHashCheck\)'
        $text | Should -Match '-SkipHashCheck:\$false'
        $text | Should -Not -Match '\$argList \+= @\(''-SkipHashCheck'', \(\[string\]\$SkipHashCheck\)'
    }

    It 'validates Install Sysnative ArgumentList before Start-Process' {
        $path = Join-Path $script:Root 'scripts/Install-StockWau.ps1'
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match 'Sysnative relaunch ArgumentList contained an empty element'
    }
}