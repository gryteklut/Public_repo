#Requires -Version 5.1
<#
.SYNOPSIS
  Self-contained RMM bootstrap: fetch the Winget WAU uninstall addon package, install stock WAU, apply addon files, register removal.
.DESCRIPTION
  Easy install: download this script from Public_repo main and run it elevated with powershell -File.
  No PackageZipUrl argument is required; the editable default at the top of this file is used.

  Custom package host: edit PackageZipUrl at the top, then upload and run this script.

  The script copies or downloads the package, extracts a zip when needed, runs Install-StockWau.ps1
  (official WAU MSI, addon apply, removal-task registration), and exits with the installer code.

  This file does not download another bootstrap.
  PackageZipUrl may be an HTTPS zip URL, a local zip path, or a local package folder.

  Command-line values override the defaults when supplied. A run with no arguments uses the top defaults.

  A thinner package zip is not published yet, so the default URL is the Public_repo main archive.
  The extractor finds winget-wau-uninstall-addon inside that zip (or a zip/folder that contains only this package).
.EXAMPLE
  # Uses the PackageZipUrl default at the top. Edit that value first if the host is different.
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Bootstrap-WauUninstallAddon.ps1
.EXAMPLE
  # Pin a hosted zip:
  #   $PackageZipUrl  = 'https://files.example.com/winget-wau-uninstall-addon.zip'
  #   $ExpectedSha256 = '<sha256>'
  #   $SkipHashCheck  = $false
#>

# ---------------------------------------------------------------------------
# Operator settings — edit these defaults when the package host is not the Public_repo main archive.
# ---------------------------------------------------------------------------
[CmdletBinding()]
param(
    # HTTPS URL, local zip path, or local package folder (package root or a parent that contains winget-wau-uninstall-addon).
    [string]$PackageZipUrl = 'https://github.com/gryteklut/Public_repo/archive/refs/heads/main.zip',

    # Optional SHA256 of the zip. When set, the hash is always checked. Leave empty while SkipHashCheck is true.
    [string]$ExpectedSha256 = '',

    # true = zip hash is optional (GitHub branch archives change). Set false and fill ExpectedSha256 to pin.
    [bool]$SkipHashCheck = $true,

    [string]$WorkRoot = '',

    [string]$PackageFolderName = 'winget-wau-uninstall-addon'
)

$ErrorActionPreference = 'Stop'

function Write-BootLog {
    param([string]$Message, [string]$Level = 'INFO')
    Write-Output ('[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message)
}

function Test-WauUninstallAddonPackageRoot {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Container)) {
        return $false
    }
    return (
        (Test-Path -LiteralPath (Join-Path $Path 'version.json')) -and
        (Test-Path -LiteralPath (Join-Path $Path 'scripts\Install-StockWau.ps1'))
    )
}

function Find-PackageRoot {
    param([string]$Root, [string]$PreferName)
    if (Test-WauUninstallAddonPackageRoot -Path $Root) {
        return (Resolve-Path -LiteralPath $Root).Path
    }
    if ($PreferName) {
        $direct = Join-Path $Root $PreferName
        if (Test-WauUninstallAddonPackageRoot -Path $direct) {
            return (Resolve-Path -LiteralPath $direct).Path
        }
    }
    $hits = @(
        Get-ChildItem -LiteralPath $Root -Recurse -Filter 'version.json' -File -ErrorAction SilentlyContinue |
            Where-Object { Test-WauUninstallAddonPackageRoot -Path $_.Directory.FullName }
    )
    if ($PreferName) {
        $preferred = $hits | Where-Object { $_.Directory.Name -eq $PreferName } | Select-Object -First 1
        if ($preferred) { return $preferred.Directory.FullName }
    }
    if ($hits.Count -gt 0) { return $hits[0].Directory.FullName }
    return $null
}

function Expand-PackageZip {
    param([string]$ZipPath, [string]$ExtractDir)
    Write-BootLog "Extracting to $ExtractDir"
    if (Test-Path -LiteralPath "$env:SystemRoot\System32\tar.exe") {
        & "$env:SystemRoot\System32\tar.exe" -xf $ZipPath -C $ExtractDir
        if ($LASTEXITCODE -ne 0) { throw "tar extract failed with exit $LASTEXITCODE" }
    }
    else {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $ExtractDir)
    }
}

function Assert-PackageZipHash {
    param([string]$ZipPath, [string]$Expected, [bool]$Skip)
    $want = ([string]$Expected).Trim()
    if (-not [string]::IsNullOrWhiteSpace($want)) {
        $hash = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne $want.ToLowerInvariant()) {
            throw "Package zip SHA256 mismatch. Expected $($want.ToLowerInvariant()), got $hash"
        }
        Write-BootLog "SHA256 OK: $hash"
        return
    }
    if (-not $Skip) {
        throw 'ExpectedSha256 is required unless SkipHashCheck is true.'
    }
    Write-BootLog 'SkipHashCheck set — not verifying zip hash' 'WARN'
}

try {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Bootstrap-WauUninstallAddon.ps1 must run elevated (Administrator / SYSTEM).'
    }

    if ([string]::IsNullOrWhiteSpace($PackageZipUrl)) {
        throw 'PackageZipUrl is empty. Edit the operator setting at the top of this script.'
    }

    Write-BootLog "PackageZipUrl=$PackageZipUrl"

    $packageRoot = $null
    if (Test-Path -LiteralPath $PackageZipUrl -PathType Container) {
        Write-BootLog "Using local package folder: $PackageZipUrl"
        $packageRoot = Find-PackageRoot -Root $PackageZipUrl -PreferName $PackageFolderName
        if (-not $packageRoot) {
            throw "Could not locate winget-wau-uninstall-addon (version.json + Install-StockWau.ps1) under $PackageZipUrl"
        }
    }
    else {
        if (-not $WorkRoot) {
            $WorkRoot = Join-Path $env:TEMP 'WauUninstallAddon-Bootstrap'
        }
        if (Test-Path -LiteralPath $WorkRoot) {
            Remove-Item -LiteralPath $WorkRoot -Recurse -Force
        }
        New-Item -ItemType Directory -Path $WorkRoot -Force | Out-Null
        $zipPath = Join-Path $WorkRoot 'package.zip'
        $extractDir = Join-Path $WorkRoot 'extract'
        New-Item -ItemType Directory -Path $extractDir -Force | Out-Null

        Write-BootLog "WorkRoot=$WorkRoot"

        if (Test-Path -LiteralPath $PackageZipUrl -PathType Leaf) {
            Write-BootLog "Using local zip: $PackageZipUrl"
            Copy-Item -LiteralPath $PackageZipUrl -Destination $zipPath -Force
        }
        else {
            Write-BootLog "Downloading $PackageZipUrl"
            Invoke-WebRequest -Uri $PackageZipUrl -OutFile $zipPath -UseBasicParsing
        }

        if (-not (Test-Path -LiteralPath $zipPath -PathType Leaf)) {
            throw "Package zip missing after download/copy: $zipPath"
        }
        Write-BootLog "Zip size=$((Get-Item -LiteralPath $zipPath).Length) bytes"

        Assert-PackageZipHash -ZipPath $zipPath -Expected $ExpectedSha256 -Skip ([bool]$SkipHashCheck)
        Expand-PackageZip -ZipPath $zipPath -ExtractDir $extractDir

        $packageRoot = Find-PackageRoot -Root $extractDir -PreferName $PackageFolderName
        if (-not $packageRoot) {
            throw "Could not locate winget-wau-uninstall-addon (version.json + Install-StockWau.ps1) under $extractDir"
        }
    }

    Write-BootLog "PackageRoot=$packageRoot"

    $installScript = Join-Path $packageRoot 'scripts\Install-StockWau.ps1'
    if (-not (Test-Path -LiteralPath $installScript)) {
        throw "Install script missing: $installScript"
    }

    $argList = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', $installScript,
        '-PackageRoot', $packageRoot
    )
    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Wait -PassThru -NoNewWindow
    Write-BootLog "Install exit code=$($p.ExitCode)"
    exit $p.ExitCode
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-BootLog $msg 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
