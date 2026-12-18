#Requires -Version 5.1
# Pester 5 — cross-platform (Linux pwsh OK)

BeforeAll {
    $root = Split-Path -Parent $PSScriptRoot
    . (Join-Path $root 'Shared/WauConfigDeployer.Paths.ps1')
    . (Join-Path $root 'Shared/WauConfigDeployer.ToastIcons.ps1')
    $script:Root = $root
    $script:IconDir = Join-Path $root 'mods/toast-icons'
    $script:IgnoredBang = Join-Path $root 'mods/toast-icons/warning-bang.png'

    function script:Get-PngIhdr {
        param([Parameter(Mandatory)][string]$Path)
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        if ($bytes.Length -lt 24) { throw "PNG too small: $Path" }
        $sig = [byte[]](137, 80, 78, 71, 13, 10, 26, 10)
        for ($i = 0; $i -lt 8; $i++) {
            if ($bytes[$i] -ne $sig[$i]) { throw "Not a PNG: $Path" }
        }
        $width = [int](($bytes[16] -shl 24) + ($bytes[17] -shl 16) + ($bytes[18] -shl 8) + $bytes[19])
        $height = [int](($bytes[20] -shl 24) + ($bytes[21] -shl 16) + ($bytes[22] -shl 8) + $bytes[23])
        $bitDepth = [int]$bytes[24]
        $colorType = [int]$bytes[25]
        return [pscustomobject]@{
            Width     = $width
            Height    = $height
            BitDepth  = $bitDepth
            ColorType = $colorType
        }
    }
}

Describe 'Toast icon package assets' {
    It 'ships 128x128 RGBA PNG files for success, error, info, and warning' {
        foreach ($name in @('success.png', 'error.png', 'info.png', 'warning.png')) {
            $path = Join-Path $script:IconDir $name
            Test-Path -LiteralPath $path | Should -BeTrue
            $ihdr = Get-PngIhdr -Path $path
            $ihdr.Width | Should -Be 128
            $ihdr.Height | Should -Be 128
            $ihdr.BitDepth | Should -Be 8
            $ihdr.ColorType | Should -Be 6
        }
    }

    It 'uses the orange bang PNG for warning.png and keeps info distinct' {
        $info = [System.IO.File]::ReadAllBytes((Join-Path $script:IconDir 'info.png'))
        $success = [System.IO.File]::ReadAllBytes((Join-Path $script:IconDir 'success.png'))
        $errorIcon = [System.IO.File]::ReadAllBytes((Join-Path $script:IconDir 'error.png'))
        $warning = [System.IO.File]::ReadAllBytes((Join-Path $script:IconDir 'warning.png'))
        $errorIcon.Length | Should -Be $warning.Length
        [System.Linq.Enumerable]::SequenceEqual($errorIcon, $warning) | Should -BeTrue
        [System.Linq.Enumerable]::SequenceEqual($info, $warning) | Should -BeFalse
        [System.Linq.Enumerable]::SequenceEqual($info, $success) | Should -BeFalse
        Test-Path -LiteralPath $script:IgnoredBang | Should -BeFalse
        Get-ChildItem -LiteralPath $script:IconDir -Filter '*.png' | ForEach-Object { $_.Name } |
            Should -Not -Contain 'warning-bang.png'
    }

    It 'documents the overlay destination in English' {
        $readme = Get-Content -LiteralPath (Join-Path $script:IconDir 'README.md') -Raw
        $readme | Should -Match 'Winget-AutoUpdate\\icons'
        $readme | Should -Match 'white sync arrows'
        $readme | Should -Match 'white check'
        $readme | Should -Match 'white exclamation'
        $readme | Should -Match '96×96 sources'
    }
}

Describe 'Install-WauConfigDeployerToastIcons' {
    It 'copies package icons over a fake WAU icons folder' {
        $pkg = Join-Path $TestDrive ('pkg-' + [guid]::NewGuid().ToString('N'))
        $wau = Join-Path $TestDrive ('wau-' + [guid]::NewGuid().ToString('N'))
        $src = Join-Path $pkg 'mods/toast-icons'
        New-Item -ItemType Directory -Path $src -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $wau 'icons') -Force | Out-Null
        foreach ($name in @('success.png', 'error.png', 'info.png', 'warning.png')) {
            Copy-Item -LiteralPath (Join-Path $script:IconDir $name) -Destination (Join-Path $src $name)
            Set-Content -LiteralPath (Join-Path $wau "icons/$name") -Value 'stock' -NoNewline
        }

        Install-WauConfigDeployerToastIcons -PackageRoot $pkg -WauInstallDir $wau

        foreach ($name in @('success.png', 'error.png', 'info.png', 'warning.png')) {
            $got = [System.IO.File]::ReadAllBytes((Join-Path $wau "icons/$name"))
            $want = [System.IO.File]::ReadAllBytes((Join-Path $src $name))
            $got.Length | Should -Be $want.Length
            [System.Linq.Enumerable]::SequenceEqual($got, $want) | Should -BeTrue
        }
    }

    It 'Apply Toast Mod persists toast icons and copies the Shared helper' {
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Apply-WauConfigDeployer.ps1') -Raw
        $text | Should -Match 'WauConfigDeployer\.ToastIcons\.ps1'
        $text | Should -Match 'toast-icons'
        $text | Should -Match 'Install-WauConfigDeployerToastIcons'
        $text | Should -Match "'ToastMod'"
    }

    It 'Deploy-ToastMod restores toast icons; Remove-UnwantedApps does not' {
        $deploy = Get-Content -LiteralPath (Join-Path $script:Root 'Deploy-ToastMod.ps1') -Raw
        $deploy | Should -Match 'Invoke-WauConfigDeployerComposition'
        $deploy | Should -Match "@\('ToastMod'\)"
        $text = Get-Content -LiteralPath (Join-Path $script:Root 'scripts/Remove-UnwantedApps.ps1') -Raw
        $text | Should -Not -Match 'Install-WauConfigDeployerToastIcons'
        $text | Should -Not -Match 'WauConfigDeployer\.ToastIcons\.ps1'
    }
}
